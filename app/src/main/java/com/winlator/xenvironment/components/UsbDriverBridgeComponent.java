package com.winlator.xenvironment.components;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.hardware.usb.UsbConstants;
import android.hardware.usb.UsbDevice;
import android.hardware.usb.UsbDeviceConnection;
import android.hardware.usb.UsbManager;
import android.net.LocalServerSocket;
import android.net.LocalSocket;
import android.os.Build;
import android.os.ParcelFileDescriptor;
import android.util.Log;

import com.hoho.android.usbserial.driver.UsbSerialDriver;
import com.winlator.serial.ComPortMapping;
import com.winlator.serial.UsbSerialHelper;
import com.winlator.xenvironment.EnvironmentComponent;

import java.io.FileDescriptor;
import java.io.IOException;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * USB bridge for Windows drivers.
 *
 * Android apps cannot enumerate /dev/bus/usb, but UsbManager hands out a usbfs
 * file descriptor for a device the user allowed. This component opens every
 * USB device (except the adapters used as COM ports) and sends its descriptor,
 * over an abstract unix socket, to Wine's wineusb.sys (patched, see
 * tools/usbbridge). wineusb wraps it with libusb and reports it to Windows as a
 * plugged USB device, so the vendor's .sys driver installed in the container
 * can load and talk to it, like on a PC.
 *
 * Protocol: "A <id>\n" + fd (SCM_RIGHTS) = attached, "R <id>\n" = detached.
 */
public class UsbDriverBridgeComponent extends EnvironmentComponent {
    private static final String TAG = "UsbDriverBridge";
    private static final long PERMISSION_TIMEOUT_MS = 30000;

    private final String socketName;
    private final List<ComPortMapping> comPortMappings;
    private final HashMap<String, UsbDeviceConnection> connections = new HashMap<>();
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private LocalServerSocket serverSocket;
    private LocalSocket client;
    private Thread acceptThread;
    private BroadcastReceiver receiver;
    private volatile boolean running = false;

    public UsbDriverBridgeComponent(String socketName, List<ComPortMapping> comPortMappings) {
        this.socketName = socketName;
        this.comPortMappings = comPortMappings;
    }

    public static String makeSocketName() {
        return "winlator.usb."+android.os.Process.myPid();
    }

    @Override
    public void start() {
        try {
            serverSocket = new LocalServerSocket(socketName);
        }
        catch (IOException e) {
            Log.e(TAG, "Failed to create the USB bridge socket", e);
            return;
        }
        running = true;

        acceptThread = new Thread(() -> {
            while (running) {
                try {
                    LocalSocket socket = serverSocket.accept();
                    worker.execute(() -> onClientConnected(socket));
                }
                catch (IOException e) {
                    if (running) Log.w(TAG, "accept failed", e);
                    break;
                }
            }
        }, "UsbDriverBridge");
        acceptThread.start();

        Context context = environment.getContext().getApplicationContext();
        receiver = new BroadcastReceiver() {
            @Override
            public void onReceive(Context ctx, Intent intent) {
                UsbDevice device = intent.getParcelableExtra(UsbManager.EXTRA_DEVICE);
                if (device == null) return;
                if (UsbManager.ACTION_USB_DEVICE_ATTACHED.equals(intent.getAction())) {
                    worker.execute(() -> attach(device));
                }
                else if (UsbManager.ACTION_USB_DEVICE_DETACHED.equals(intent.getAction())) {
                    worker.execute(() -> detach(device.getDeviceName()));
                }
            }
        };
        IntentFilter filter = new IntentFilter();
        filter.addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED);
        filter.addAction(UsbManager.ACTION_USB_DEVICE_DETACHED);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(receiver, filter, Context.RECEIVER_EXPORTED);
        }
        else context.registerReceiver(receiver, filter);
    }

    @Override
    public void stop() {
        running = false;
        if (receiver != null) {
            try {
                environment.getContext().getApplicationContext().unregisterReceiver(receiver);
            }
            catch (Exception e) {}
            receiver = null;
        }
        try {
            if (serverSocket != null) serverSocket.close();
        }
        catch (IOException e) {}
        worker.execute(() -> {
            closeClient();
            for (UsbDeviceConnection connection : connections.values()) connection.close();
            connections.clear();
        });
        worker.shutdown();
    }

    private void onClientConnected(LocalSocket socket) {
        closeClient();
        client = socket;
        Log.i(TAG, "wineusb connected");

        UsbManager usbManager = UsbSerialHelper.getUsbManager(environment.getContext());
        if (usbManager == null) return;
        for (UsbDevice device : usbManager.getDeviceList().values()) attach(device);
    }

    private void closeClient() {
        if (client != null) {
            try {
                client.close();
            }
            catch (IOException e) {}
            client = null;
        }
    }

    /** Devices used through the COM port bridge stay there. */
    private HashSet<String> getSerialDeviceNames() {
        HashSet<String> names = new HashSet<>();
        boolean hasMapping = false;
        for (ComPortMapping mapping : comPortMappings) {
            if (!mapping.isVirtual()) hasMapping = true;
        }
        if (!hasMapping) return names;

        for (UsbSerialDriver driver : UsbSerialHelper.findAllDrivers(environment.getContext())) {
            UsbDevice device = driver.getDevice();
            for (ComPortMapping mapping : comPortMappings) {
                if (mapping.matches(device)) {
                    names.add(device.getDeviceName());
                    break;
                }
            }
        }
        return names;
    }

    private void attach(UsbDevice device) {
        if (!running || client == null) return;
        String id = device.getDeviceName();
        if (connections.containsKey(id)) return;
        if (!isDriverCandidate(device)) return;
        if (getSerialDeviceNames().contains(id)) return;

        Context context = environment.getContext();
        UsbManager usbManager = UsbSerialHelper.getUsbManager(context);
        if (usbManager == null) return;
        if (!UsbSerialHelper.requestPermissionBlocking(context, device, PERMISSION_TIMEOUT_MS)) {
            Log.w(TAG, "USB permission denied for "+id);
            return;
        }

        UsbDeviceConnection connection = usbManager.openDevice(device);
        if (connection == null) {
            Log.w(TAG, "Failed to open "+id);
            return;
        }

        try (ParcelFileDescriptor pfd = ParcelFileDescriptor.fromFd(connection.getFileDescriptor())) {
            client.setFileDescriptorsForSend(new FileDescriptor[]{pfd.getFileDescriptor()});
            send("A "+id+"\n");
            client.setFileDescriptorsForSend(null);
            connections.put(id, connection);
            Log.i(TAG, String.format("Sent %s (%04x:%04x) to wineusb", id, device.getVendorId(), device.getProductId()));
        }
        catch (IOException e) {
            Log.w(TAG, "Failed to send "+id, e);
            connection.close();
        }
    }

    /**
     * Hubs, keyboards/mice (HID boot interfaces) and USB drives are left to
     * Android: no Windows driver is needed for them and opening them would
     * only show useless permission dialogs.
     */
    private static boolean isDriverCandidate(UsbDevice device) {
        int deviceClass = device.getDeviceClass();
        if (deviceClass == UsbConstants.USB_CLASS_HUB || deviceClass == UsbConstants.USB_CLASS_MASS_STORAGE) return false;
        int count = device.getInterfaceCount();
        if (count == 0) return true;
        boolean onlyAndroidOwned = true;
        for (int i = 0; i < count; i++) {
            android.hardware.usb.UsbInterface usbInterface = device.getInterface(i);
            int c = usbInterface.getInterfaceClass();
            boolean hidBoot = c == UsbConstants.USB_CLASS_HID && usbInterface.getInterfaceSubclass() == 1;
            if (!hidBoot && c != UsbConstants.USB_CLASS_MASS_STORAGE && c != UsbConstants.USB_CLASS_HUB) {
                onlyAndroidOwned = false;
                break;
            }
        }
        return !onlyAndroidOwned;
    }

    private void detach(String id) {
        UsbDeviceConnection connection = connections.remove(id);
        if (connection == null) return;
        try {
            if (client != null) send("R "+id+"\n");
        }
        catch (IOException e) {}
        connection.close();
    }

    private void send(String line) throws IOException {
        OutputStream out = client.getOutputStream();
        out.write(line.getBytes(StandardCharsets.US_ASCII));
        out.flush();
    }
}
