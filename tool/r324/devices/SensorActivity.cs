// Observe Media Foundation streaming state for one test process. No sample,
// camera name, device path, identifier or unrelated process data is retained.
using System;
using System.Runtime.InteropServices;

namespace GrChat.Lab {
    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("D0CEF145-B3F4-4340-A2E5-7A5080CA05CB")]
    internal interface IMFSensorActivityMonitor {
        void Start();
        void Stop();
    }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("683F7A5E-4A19-43CD-B1A9-DBF4AB3F7777")]
    public interface IMFSensorActivitiesReport {
        void GetCount(out uint count);
        void GetActivityReport(uint index, out IMFSensorActivityReport report);
    }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("3E8C4BE1-A8C2-4528-90DE-2851BDE5FEAD")]
    public interface IMFSensorActivityReport {
        void GetFriendlyName();
        void GetSymbolicLink();
        void GetProcessCount(out uint count);
        void GetProcessActivity(uint index, out IMFSensorProcessActivity activity);
    }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("39DC7F4A-B141-4719-813C-A7F46162A2B8")]
    public interface IMFSensorProcessActivity {
        void GetProcessId(out uint pid);
        void GetStreamingState([MarshalAs(UnmanagedType.Bool)] out bool streaming);
    }

    [ComVisible(true), InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("DE5072EE-DBE3-46DC-8A87-B6F631194751")]
    public interface IMFSensorActivitiesReportCallback {
        [PreserveSig]
        int OnActivitiesReport(IMFSensorActivitiesReport activities);
    }

    [ComVisible(true), ClassInterface(ClassInterfaceType.None)]
    public sealed class SensorActivity : IMFSensorActivitiesReportCallback, IDisposable {
        [DllImport("mfplat.dll", ExactSpelling = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern int MFStartup(uint version, uint flags);

        [DllImport("mfplat.dll", ExactSpelling = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern int MFShutdown();

        [DllImport("mfsensorgroup.dll", ExactSpelling = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern int MFCreateSensorActivityMonitor(
            IMFSensorActivitiesReportCallback listener, out IMFSensorActivityMonitor monitor);

        private readonly object sync = new object();
        private readonly uint pid;
        private IMFSensorActivityMonitor monitor;
        private bool disposed;
        private int starts, stops, disappearances, errors;
        private string status = "unobserved";

        public SensorActivity(uint pid) {
            this.pid = pid;
            // mfapi.h MF_VERSION and MFSTARTUP_NOSOCKET.
            Marshal.ThrowExceptionForHR(MFStartup(0x00020070, 1));
            try {
                Marshal.ThrowExceptionForHR(MFCreateSensorActivityMonitor(this, out monitor));
                monitor.Start();
            } catch {
                Dispose();
                throw;
            }
        }

        public int OnActivitiesReport(IMFSensorActivitiesReport activities) {
            try {
                bool found = false;
                bool streaming = false;
                activities.GetCount(out uint sensors);
                for (uint i = 0; i < sensors; i++) {
                    activities.GetActivityReport(i, out var report);
                    try {
                        report.GetProcessCount(out uint count);
                        for (uint j = 0; j < count; j++) {
                            report.GetProcessActivity(j, out var activity);
                            try {
                                activity.GetProcessId(out uint owner);
                                if (owner != pid) continue;
                                activity.GetStreamingState(out bool active);
                                found = true;
                                streaming |= active;
                            } finally { Marshal.ReleaseComObject(activity); }
                        }
                    } finally { Marshal.ReleaseComObject(report); }
                }
                lock (sync) {
                    if (disposed) return 0;
                    if (streaming) {
                        if (status != "streaming") starts++;
                        status = "streaming";
                    } else if (found) {
                        if (status == "streaming") stops++;
                        status = "idle";
                    } else if (status == "streaming" || status == "idle") {
                        // An absent entry is not an explicit streaming=false event.
                        disappearances++;
                        status = "absent";
                    }
                }
            } catch (Exception) {
                lock (sync) { errors++; }
            }
            return 0;
        }

        public object Snapshot() {
            lock (sync) {
                return new { status, starts, stops, disappearances, errors };
            }
        }

        public void Dispose() {
            lock (sync) {
                if (disposed) return;
                disposed = true;
            }
            try {
                if (monitor != null) {
                    try { monitor.Stop(); }
                    finally { Marshal.ReleaseComObject(monitor); }
                }
            } finally { MFShutdown(); }
        }
    }
}
