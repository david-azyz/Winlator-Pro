#!/usr/bin/env python3
"""Patch Wine's dlls/wineusb.sys/unixlib.c for Android (Winlator Pro).

On Android an app cannot enumerate /dev/bus/usb (SELinux); it can only open a
device through UsbManager, which hands out a usbfs file descriptor. Winlator
Pro keeps those descriptors and sends them, with SCM_RIGHTS, over the abstract
unix socket named in WINLATOR_USB_SOCKET. This patch makes wineusb:
  - start libusb without device discovery,
  - receive the descriptors and wrap them with libusb_wrap_sys_device,
  - report them to Windows exactly like a hotplugged device.
When WINLATOR_USB_SOCKET is not set, the original hotplug code is used.

Protocol (one line per message, text):
  "A <id>\\n" + one fd (SCM_RIGHTS)   device attached
  "R <id>\\n"                         device detached
"""
import sys

path = sys.argv[1]
s = open(path).read()


def rep(old, new, count=1):
    global s
    if s.count(old) < 1:
        sys.exit("patch failed, not found: " + old[:80])
    s = s.replace(old, new, count)


rep('#include <pthread.h>\n', '''#include <pthread.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
''')

# thread-safe event queue (the fd thread queues events too)
rep('static pthread_mutex_t device_mutex = PTHREAD_MUTEX_INITIALIZER;\n',
    '''static pthread_mutex_t device_mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t event_mutex = PTHREAD_MUTEX_INITIALIZER;
''')
rep('''static void queue_event(const struct usb_event *event)
{
    if (array_reserve''', '''static void queue_event(const struct usb_event *event)
{
    pthread_mutex_lock(&event_mutex);
    if (array_reserve''')
rep('''        ERR("Failed to queue event.\\n");
}''', '''        ERR("Failed to queue event.\\n");
    pthread_mutex_unlock(&event_mutex);
}''')
rep('''static bool get_event(struct usb_event *event)
{
    if (!usb_event_count) return false;

    *event = usb_events[0];
    if (--usb_event_count)
        memmove(usb_events, usb_events + 1, usb_event_count * sizeof(*usb_events));

    return true;
}''', '''static bool get_event(struct usb_event *event)
{
    pthread_mutex_lock(&event_mutex);
    if (!usb_event_count)
    {
        pthread_mutex_unlock(&event_mutex);
        return false;
    }

    *event = usb_events[0];
    if (--usb_event_count)
        memmove(usb_events, usb_events + 1, usb_event_count * sizeof(*usb_events));

    pthread_mutex_unlock(&event_mutex);
    return true;
}''')

# add_usb_device: accept an already open handle
rep('''static void add_usb_device(libusb_device *libusb_device)
{''', '''static void add_usb_device_handle(libusb_device *libusb_device, libusb_device_handle *handle);

static void add_usb_device(libusb_device *libusb_device)
{
    add_usb_device_handle(libusb_device, NULL);
}

static void add_usb_device_handle(libusb_device *libusb_device, libusb_device_handle *handle)
{''')
rep('''    if ((ret = libusb_open(libusb_device, &unix_device->handle)))
    {''', '''    if (handle)
        unix_device->handle = handle;
    else if ((ret = libusb_open(libusb_device, &unix_device->handle)))
    {''')

# Android fd receiver
rep('''static int LIBUSB_CALL hotplug_cb(''', '''/* ---- Winlator Pro: devices handed over by Android ---- */

struct android_device
{
    struct android_device *next;
    char id[128];
    libusb_device_handle *handle;
};

static struct android_device *android_devices;
static pthread_t android_thread;
static int android_sock = -1;
static bool android_mode;

static int android_recv(int sock, char *line, size_t size, int *fd)
{
    char cmsgbuf[CMSG_SPACE(sizeof(int))];
    struct msghdr msg = {0};
    struct iovec iov;
    struct cmsghdr *cmsg;
    size_t len = 0;
    ssize_t n;

    *fd = -1;
    while (len < size - 1)
    {
        iov.iov_base = line + len;
        iov.iov_len = 1;
        msg.msg_iov = &iov;
        msg.msg_iovlen = 1;
        msg.msg_control = cmsgbuf;
        msg.msg_controllen = sizeof(cmsgbuf);
        n = recvmsg(sock, &msg, 0);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return -1;
        for (cmsg = CMSG_FIRSTHDR(&msg); cmsg; cmsg = CMSG_NXTHDR(&msg, cmsg))
        {
            if (cmsg->cmsg_level == SOL_SOCKET && cmsg->cmsg_type == SCM_RIGHTS)
                memcpy(fd, CMSG_DATA(cmsg), sizeof(int));
        }
        if (line[len] == '\\n') break;
        len++;
    }
    line[len] = 0;
    return len;
}

static void android_add(const char *id, int fd)
{
    libusb_device_handle *handle;
    struct android_device *dev;
    int ret;

    if ((ret = libusb_wrap_sys_device(NULL, (intptr_t)fd, &handle)))
    {
        ERR("Failed to wrap Android USB device %s (fd %d): %s\\n", id, fd, libusb_strerror(ret));
        close(fd);
        return;
    }
    if (!(dev = calloc(1, sizeof(*dev))))
    {
        libusb_close(handle);
        return;
    }
    snprintf(dev->id, sizeof(dev->id), "%s", id);
    dev->handle = handle;
    dev->next = android_devices;
    android_devices = dev;

    TRACE("Android USB device %s attached (fd %d).\\n", id, fd);
    add_usb_device_handle(libusb_get_device(handle), handle);
    libusb_interrupt_event_handler(NULL);
}

static void android_remove(const char *id)
{
    struct android_device **pdev, *dev;

    for (pdev = &android_devices; (dev = *pdev); pdev = &dev->next)
    {
        if (strcmp(dev->id, id)) continue;
        *pdev = dev->next;
        TRACE("Android USB device %s detached.\\n", id);
        pthread_mutex_lock(&device_mutex);
        remove_usb_device(libusb_get_device(dev->handle));
        pthread_mutex_unlock(&device_mutex);
        free(dev);
        libusb_interrupt_event_handler(NULL);
        return;
    }
}

/* The receiver thread is a plain pthread, not a Wine thread: it must not
 * call Wine's debug output (it needs a TEB). It only queues the messages;
 * usb_main_loop (a Wine thread) processes them. */
struct android_msg
{
    struct android_msg *next;
    char type;
    char id[128];
    int fd;
};
static struct android_msg *android_msgs;
static pthread_mutex_t android_mutex = PTHREAD_MUTEX_INITIALIZER;

static void android_process_pending(void)
{
    struct android_msg *msg, *list, *prev = NULL;

    pthread_mutex_lock(&android_mutex);
    list = android_msgs;
    android_msgs = NULL;
    pthread_mutex_unlock(&android_mutex);

    /* reverse to keep the arrival order */
    while (list) { msg = list->next; list->next = prev; prev = list; list = msg; }

    while ((msg = prev))
    {
        prev = msg->next;
        if (msg->type == 'A' && msg->fd >= 0)
            android_add(msg->id, msg->fd);
        else
        {
            if (msg->fd >= 0) close(msg->fd);
            if (msg->type == 'R') android_remove(msg->id);
        }
        free(msg);
    }
}

static void *android_thread_proc(void *arg)
{
    struct android_msg *msg;
    char line[128];
    int fd;

    while (!thread_shutdown && android_recv(android_sock, line, sizeof(line), &fd) >= 0)
    {
        if (!(msg = calloc(1, sizeof(*msg))))
        {
            if (fd >= 0) close(fd);
            continue;
        }
        msg->type = (line[0] && line[1] == ' ') ? line[0] : 0;
        snprintf(msg->id, sizeof(msg->id), "%s", line[0] ? line + 2 : "");
        msg->fd = fd;
        pthread_mutex_lock(&android_mutex);
        msg->next = android_msgs;
        android_msgs = msg;
        pthread_mutex_unlock(&android_mutex);
        libusb_interrupt_event_handler(NULL);
    }
    return NULL;
}

static bool android_start(void)
{
    const char *name = getenv("WINLATOR_USB_SOCKET");
    struct sockaddr_un addr = {0};
    socklen_t addrlen;
    int sock;

    if (!name || !*name) return false;

    if ((sock = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0)) < 0)
    {
        ERR("socket failed: %s\\n", strerror(errno));
        return false;
    }
    addr.sun_family = AF_UNIX;
    /* abstract namespace: sun_path[0] = 0 */
    snprintf(addr.sun_path + 1, sizeof(addr.sun_path) - 1, "%s", name);
    addrlen = offsetof(struct sockaddr_un, sun_path) + 1 + strlen(name);
    if (connect(sock, (struct sockaddr *)&addr, addrlen) < 0)
    {
        ERR("Failed to connect to the Winlator USB bridge %s: %s\\n", name, strerror(errno));
        close(sock);
        return false;
    }
    android_sock = sock;
    if (pthread_create(&android_thread, NULL, android_thread_proc, NULL))
    {
        close(sock);
        android_sock = -1;
        return false;
    }
    return true;
}

static int LIBUSB_CALL hotplug_cb(''')

rep('''static NTSTATUS usb_init(void *args)
{
    int ret;

    if ((ret = libusb_init(NULL)))''', '''static NTSTATUS usb_init(void *args)
{
    int ret;

    if (getenv("WINLATOR_USB_SOCKET"))
    {
        /* Android: no /dev/bus/usb access, devices come from the app */
        libusb_set_option(NULL, LIBUSB_OPTION_NO_DEVICE_DISCOVERY);
        if ((ret = libusb_init(NULL)))
        {
            ERR("Failed to initialize libusb: %s\\n", libusb_strerror(ret));
            return STATUS_UNSUCCESSFUL;
        }
        android_mode = android_start();
        if (!android_mode) WARN("Winlator USB bridge not available.\\n");
        return STATUS_SUCCESS;
    }

    if ((ret = libusb_init(NULL)))''')

rep('''static NTSTATUS usb_exit(void *args)
{
    libusb_hotplug_deregister_callback(NULL, hotplug_cb_handle);''', '''static NTSTATUS usb_exit(void *args)
{
    if (android_sock >= 0)
    {
        shutdown(android_sock, SHUT_RDWR);
        close(android_sock);
        android_sock = -1;
    }
    else if (!getenv("WINLATOR_USB_SOCKET"))
        libusb_hotplug_deregister_callback(NULL, hotplug_cb_handle);''')

rep("""    while (!thread_shutdown)
    {
        if (get_event(params->event)) return STATUS_PENDING;""", """    while (!thread_shutdown)
    {
        if (android_mode) android_process_pending();
        if (get_event(params->event)) return STATUS_PENDING;""")

open(path, 'w').write(s)
print("wineusb patched for the Winlator USB bridge")
