// Private Profile-only instrumentation. Only counters and sizes from this process.
// No screenshots, titles, handles, ETL files or ETW payloads are exported.
#pragma once
#include <windows.h>
#include <dwmapi.h>
#include <dxgi1_4.h>
#include <psapi.h>
#include <evntrace.h>
#include <evntcons.h>
#include <wrl/client.h>
#include <atomic>
#include <array>
#include <cstdint>
#include <cstdio>
#include <mutex>
#include <thread>
#include <vector>

#pragma comment(lib,"advapi32.lib")
#pragma comment(lib,"dxgi.lib")
#pragma comment(lib,"dwmapi.lib")
#pragma comment(lib,"psapi.lib")

namespace grmeasure {
using i64 = std::int64_t;
inline i64 clock() {
  LARGE_INTEGER n{};
  QueryPerformanceCounter(&n);
  return n.QuadPart;
}

struct Event { i64 t, end; int kind, width, height, dpi; };
inline std::mutex lock;
inline std::vector<Event> events;
inline std::atomic<bool> recording{false};
inline std::atomic<HWND> ourWindow{nullptr};
inline void record(Event ev) {
  std::lock_guard<std::mutex> guard(lock);
  if (events.size() < 24000) events.push_back(ev);
}
struct WindowEvent {
  i64 t = 0;
  HWND hwnd;
  UINT kind;
  WindowEvent(HWND window, UINT msg) : hwnd(window), kind(msg) {
    ourWindow = window;
    if (recording && (msg == WM_SIZE || msg == WM_DPICHANGED ||
        msg == WM_PAINT || msg == WM_WINDOWPOSCHANGED ||
        msg == WM_ENTERSIZEMOVE || msg == WM_EXITSIZEMOVE)) t = clock();
  }
  ~WindowEvent() {
    if (!t) return;
    auto end = clock();
    RECT r{};
    GetClientRect(hwnd, &r);
    record({t,end,static_cast<int>(kind),static_cast<int>(r.right),static_cast<int>(r.bottom),
        static_cast<int>(GetDpiForWindow(hwnd))});
  }
};

struct TraceConfig {
  EVENT_TRACE_PROPERTIES props{};
  WCHAR session[96]{};
};
inline TraceConfig tc;
inline WCHAR name[96]{};
inline TRACEHANDLE session = 0;
inline TRACEHANDLE trace = INVALID_PROCESSTRACE_HANDLE;
inline std::thread consumer;
inline ULONG result[5]{};
inline std::atomic<ULONG> accepted{0};
constexpr GUID dxgi = {0xca11c036,0x0102,0x4a2d,{0xa6,0xad,0xf0,0x3c,0xfe,0xd5,0xd3,0xc9}};
constexpr GUID comp = {0xc44219d0,0xf344,0x11df,{0xa5,0xe2,0xb3,0x07,0xdf,0xd7,0x20,0x85}};
constexpr GUID dwmc = {0x9e9bba3c,0x2e38,0x40cb,{0x99,0xf4,0x9e,0x82,0x81,0x42,0x51,0x64}};
inline void WINAPI onEvent(EVENT_RECORD* ev) {
  const auto& h = ev->EventHeader;
  if (h.ProcessId != GetCurrentProcessId()) return;
  const int provider = IsEqualGUID(h.ProviderId,dxgi) ? 1 :
      IsEqualGUID(h.ProviderId,comp) ? 2 : IsEqualGUID(h.ProviderId,dwmc) ? 3 : 0;
  if (!provider) return;
  ++accepted;
  const int id = h.EventDescriptor.Id;
  if ((provider == 1 && (id == 42 || id == 43 || id == 45 || id == 46 || id == 47 || id == 48))
      || (provider == 2 && (id == 8 || id == 9 || id == 54 || (id >= 60 && id <= 65)))
      || (provider == 3 && (id == 15 || id == 16 || id == 141))) {
    record({h.TimeStamp.QuadPart,0,provider*10000+id,0,0,0});
  }
}

inline void stopTrace() {
  if (session) {
    ControlTraceW(session,name,&tc.props,EVENT_TRACE_CONTROL_STOP);
    session = 0;
  }
  if (trace != INVALID_PROCESSTRACE_HANDLE) {
    CloseTrace(trace);
    trace = INVALID_PROCESSTRACE_HANDLE;
  }
  if (consumer.joinable()) consumer.join();
}
inline void startTrace() {
  DWORD pid = GetCurrentProcessId();
  swprintf_s(name,L"GRChatProfile_%lu",pid);
  auto& p = tc.props;
  p.Wnode.BufferSize = sizeof(tc);
  p.Wnode.Flags = WNODE_FLAG_TRACED_GUID;
  p.Wnode.ClientContext = 1;
  p.LoggerNameOffset = sizeof(EVENT_TRACE_PROPERTIES);
  p.LogFileMode = EVENT_TRACE_REAL_TIME_MODE | EVENT_TRACE_NO_PER_PROCESSOR_BUFFERING;
  p.FlushTimer = 1;
  p.BufferSize = 64;
  p.MinimumBuffers = 4;
  p.MaximumBuffers = 16;
  result[0] = StartTraceW(&session,name,&p);
  if (result[0] != ERROR_SUCCESS) { session = 0; return; }
  EVENT_TRACE_LOGFILEW log{};
  log.LoggerName = name;
  log.ProcessTraceMode = PROCESS_TRACE_MODE_REAL_TIME | PROCESS_TRACE_MODE_EVENT_RECORD |
      PROCESS_TRACE_MODE_RAW_TIMESTAMP;
  log.EventRecordCallback = onEvent;
  trace = OpenTraceW(&log);
  if (trace == INVALID_PROCESSTRACE_HANDLE) { result[1]=GetLastError(); stopTrace(); return; }
  consumer = std::thread([handle=trace] { auto h=handle; ProcessTrace(&h,1,nullptr,nullptr); });
  EVENT_FILTER_DESCRIPTOR filter{};
  filter.Type=EVENT_FILTER_TYPE_PID;
  filter.Ptr=reinterpret_cast<ULONGLONG>(&pid);
  filter.Size=sizeof(pid);
  ENABLE_TRACE_PARAMETERS params{};
  params.Version=ENABLE_TRACE_PARAMETERS_VERSION_2;
  params.EnableFilterDesc=&filter;
  params.FilterDescCount=1;
  const GUID* providers[]={&dxgi,&comp,&dwmc};
  for (int i=0;i<3;i++) {
    result[2+i]=EnableTraceEx2(session,providers[i],EVENT_CONTROL_CODE_ENABLE_PROVIDER,
        TRACE_LEVEL_VERBOSE,0,0,0,&params);
  }
}

using Adapter = Microsoft::WRL::ComPtr<IDXGIAdapter3>;
inline std::vector<Adapter> adapters;
inline std::vector<std::array<i64,25>> samples;
inline void initGpu() {
  Microsoft::WRL::ComPtr<IDXGIFactory1> factory;
  if (FAILED(CreateDXGIFactory1(IID_PPV_ARGS(&factory)))) return;
  for (UINT i=0;;++i) {
    Microsoft::WRL::ComPtr<IDXGIAdapter1> adapter;
    if (FAILED(factory->EnumAdapters1(i,&adapter))) break;
    Adapter gpu;
    if (SUCCEEDED(adapter.As(&gpu))) adapters.push_back(gpu);
  }
}
inline void sample(i64 index) {
  PROCESS_MEMORY_COUNTERS_EX p{};
  const auto process=GetCurrentProcess();
  GetProcessMemoryInfo(process,reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&p),sizeof(p));
  DWORD handles=0;
  GetProcessHandleCount(process,&handles);
  DWM_TIMING_INFO t{};
  t.cbSize=sizeof(t);
  HRESULT hr=DwmGetCompositionTimingInfo(nullptr,&t);
  i64 dedicated=0,shared=0,queried=0;
  for (auto& adapter:adapters) {
    DXGI_QUERY_VIDEO_MEMORY_INFO info{};
    if (SUCCEEDED(adapter->QueryVideoMemoryInfo(0,DXGI_MEMORY_SEGMENT_GROUP_LOCAL,&info))) {
      dedicated+=static_cast<i64>(info.CurrentUsage);
      queried++;
    }
    if (SUCCEEDED(adapter->QueryVideoMemoryInfo(0,DXGI_MEMORY_SEGMENT_GROUP_NON_LOCAL,&info))) {
      shared+=static_cast<i64>(info.CurrentUsage);
    }
  }
  HEAP_SUMMARY heap{};
  heap.cb=sizeof(heap);
  BOOL heapOK=HeapSummary(GetProcessHeap(),0,&heap);
  std::array<i64,25> row{
      index,clock(),static_cast<i64>(p.WorkingSetSize),static_cast<i64>(p.PrivateUsage),
      handles,GetGuiResources(process,GR_GDIOBJECTS),GetGuiResources(process,GR_USEROBJECTS),
      GetProcessHeaps(0,nullptr),queried,dedicated,shared,GetDpiForWindow(ourWindow.load()),hr,
      static_cast<i64>(t.qpcRefreshPeriod),static_cast<i64>(t.cRefresh),
      static_cast<i64>(t.cFramesDisplayed),static_cast<i64>(t.cFramesDropped),
      static_cast<i64>(t.cFramesLate),static_cast<i64>(t.cFramesMissed),t.cFramesOutstanding,
      static_cast<i64>(t.qpcVBlank),heapOK,static_cast<i64>(heap.cbAllocated),
      static_cast<i64>(heap.cbCommitted),static_cast<i64>(heap.cbReserved)};
  samples.push_back(row);
}
inline bool dump() {
  WCHAR path[2048]{};
  const auto len=GetEnvironmentVariableW(L"GRCHAT_METRICS_FILE",path,2048);
  if (!len || len>=2048) return false;
  FILE* file=nullptr;
  if (_wfopen_s(&file,path,L"wb")!=0 || !file) return false;
  LARGE_INTEGER freq{};
  QueryPerformanceFrequency(&freq);
  fprintf(file,"{\"qpcFrequency\":%lld,\"etw\":[%lu,%lu,%lu,%lu,%lu],\"accepted\":%lu,\"lost\":%lu,\"events\":[",
      freq.QuadPart,result[0],result[1],result[2],result[3],result[4],
      accepted.load(),tc.props.EventsLost);
  {
    std::lock_guard<std::mutex> guard(lock);
    bool comma=false;
    for (const auto& ev:events) {
      fprintf(file,"%s[%lld,%lld,%d,%d,%d,%d]",comma?",":"",ev.t,ev.end,ev.kind,ev.width,ev.height,ev.dpi);
      comma=true;
    }
  }
  fprintf(file,"],\"samples\":[");
  bool comma=false;
  for (const auto& row:samples) {
    fprintf(file,"%s[",comma?",":"");
    for(size_t i=0;i<row.size();i++) fprintf(file,"%s%lld",i?",":"",row[i]);
    fprintf(file,"]");
    comma=true;
  }
  fprintf(file,"]}");
  return fclose(file)==0;
}
}  // namespace grmeasure

extern "C" __declspec(dllexport) std::int64_t grchat_mark(std::int64_t code) {
  using namespace grmeasure;
  if (code==-1) {
    initGpu();
    events.reserve(5000);
    samples.reserve(1000);
  } else if (code==-2) {
    startTrace();
  } else if (code==-3) {
    recording=true;
  } else if (code==-4) {
    recording=false;
    stopTrace();
  } else if (code==-5) {
    return dump()?1:0;
  } else if (code>=0) {
    sample(code);
  }
  return grmeasure::clock();
}
