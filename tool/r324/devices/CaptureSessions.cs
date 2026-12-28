// Read-only WASAPI session snapshot for a single test PID. The interfaces are
// ordered as in mmdeviceapi.h and audiopolicy.h. Unused vtable slots are never
// called. No capture client or audio buffer is opened by this monitor.
using System;
using System.Runtime.InteropServices;

namespace GrChat.Lab {
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    internal class MMDeviceEnumerator {}

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("A95664D2-9614-4F35-A746-DE8DB63617E6")]
    internal interface IMMDeviceEnumerator {
        void EnumAudioEndpoints(int flow, uint mask, out IMMDeviceCollection devices);
    }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E")]
    internal interface IMMDeviceCollection {
        void GetCount(out int count);
        void Item(int index, out IMMDevice device);
    }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("D666063F-1587-4E43-81F1-B948E807363F")]
    internal interface IMMDevice {
        void Activate(ref Guid iid, uint context, IntPtr args, [MarshalAs(UnmanagedType.Interface)] out IAudioSessionManager2 manager);
    }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F")]
    internal interface IAudioSessionManager2 {
        void GetAudioSessionControl();
        void GetSimpleAudioVolume();
        void GetSessionEnumerator(out IAudioSessionEnumerator sessions);
    }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8")]
    internal interface IAudioSessionEnumerator {
        void GetCount(out int count);
        void GetSession(int index, [MarshalAs(UnmanagedType.IUnknown)] out object control);
    }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("BFB7FF88-7239-4FC9-8FA2-07C950BE9C6D")]
    internal interface IAudioSessionControl2 {
        void GetState(out int state);
        void GetDisplayName();
        void SetDisplayName();
        void GetIconPath();
        void SetIconPath();
        void GetGroupingParam();
        void SetGroupingParam();
        void RegisterAudioSessionNotification();
        void UnregisterAudioSessionNotification();
        void GetSessionIdentifier();
        void GetSessionInstanceIdentifier();
        [PreserveSig] int GetProcessId(out uint pid);
    }

    public static class CaptureSessions {
        public static int Active(uint pid) {
            var enumerator = (IMMDeviceEnumerator)new MMDeviceEnumerator();
            try {
                enumerator.EnumAudioEndpoints(1, 1, out var devices); // eCapture, DEVICE_STATE_ACTIVE
                try {
                    devices.GetCount(out int count);
                    int active = 0;
                    for (int i = 0; i < count; i++) {
                        devices.Item(i, out var device);
                        try { active += PerInput(device, pid); }
                        finally { Marshal.ReleaseComObject(device); }
                    }
                    return active;
                } finally { Marshal.ReleaseComObject(devices); }
            } finally { Marshal.ReleaseComObject(enumerator); }
        }

        static int PerInput(IMMDevice device, uint pid) {
            Guid iid = typeof(IAudioSessionManager2).GUID;
            device.Activate(ref iid, 23, IntPtr.Zero, out var manager);
            try {
                manager.GetSessionEnumerator(out var sessions);
                try {
                    sessions.GetCount(out int count);
                    int active = 0;
                    for (int i = 0; i < count; i++) {
                        sessions.GetSession(i, out var obj);
                        try {
                            var control = (IAudioSessionControl2)obj;
                            // Reject ambiguous cross-process sessions and failures.
                            if (control.GetProcessId(out uint owner) != 0 || owner != pid) continue;
                            control.GetState(out int state);
                            if (state == 1) active++; // AudioSessionStateActive
                        } finally { Marshal.ReleaseComObject(obj); }
                    }
                    return active;
                } finally { Marshal.ReleaseComObject(sessions); }
            } finally { Marshal.ReleaseComObject(manager); }
        }
    }
}
