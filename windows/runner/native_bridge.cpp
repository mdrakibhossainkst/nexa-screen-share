// Nexa Screen Share — Windows native bridge.
//
// Capture : DXGI Desktop Duplication per monitor (IDXGIOutputDuplication),
//           GDI BitBlt fallback per monitor when DXGI is unavailable.
// Encode  : WIC JPEG encoder (IWICBitmapEncoder), quality from Dart.
// Audio in: WASAPI loopback on the default render endpoint, converted to
//           PCM16 48 kHz stereo.
// Audio out: waveOut PCM16 playback of PCM fed from Dart.
// Control : SetCursorPos + SendInput (mouse, wheel, keys, Unicode text).
//
// Only the Windows SDK is used: d3d11, dxgi, windowscodecs, ole32, uuid,
// winmm, avrt. C++17, Windows 10/11 64-bit. See NOTES.md.

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00  // Windows 10
#endif

#include <initguid.h>
#include "native_bridge.h"

#include <windows.h>
#include <objbase.h>
#include <ocidl.h>
#include <oleauto.h>

#include <audioclient.h>
#include <avrt.h>
#include <d3d11.h>
#include <dxgi1_2.h>
#include <mmdeviceapi.h>
#include <mmsystem.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/event_channel.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstring>
#include <deque>
#include <iterator>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

// Also listed in NOTES.md for CMakeLists.txt; the pragmas make the file
// link correctly even if a lib is forgotten there.
#pragma comment(lib, "d3d11.lib")
#pragma comment(lib, "dxgi.lib")
#pragma comment(lib, "windowscodecs.lib")
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "uuid.lib")
#pragma comment(lib, "winmm.lib")
#pragma comment(lib, "avrt.lib")

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
using Microsoft::WRL::ComPtr;

constexpr char kMethodChannelName[] = "nexa/screen_share";
constexpr char kEventChannelName[] = "nexa/screen_share/events";
constexpr UINT kEventMessage = WM_APP + 0x4E53;  // "NS"
constexpr int kAudioSampleRate = 48000;
constexpr int kAudioChannels = 2;

// ---------------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------------

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) return std::string();
  const int len = ::WideCharToMultiByte(CP_UTF8, 0, wide.data(),
                                        static_cast<int>(wide.size()),
                                        nullptr, 0, nullptr, nullptr);
  if (len <= 0) return std::string();
  std::string out(static_cast<size_t>(len), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, wide.data(),
                        static_cast<int>(wide.size()), out.data(), len,
                        nullptr, nullptr);
  return out;
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return std::wstring();
  const int len = ::MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (len <= 0) return std::wstring();
  std::wstring out(static_cast<size_t>(len), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                        static_cast<int>(utf8.size()), out.data(), len);
  return out;
}

std::string ToLowerAscii(std::string s) {
  for (char& c : s) {
    if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
  }
  return s;
}

const EncodableMap* AsMap(const EncodableValue* value) {
  if (value == nullptr) return nullptr;
  return std::get_if<EncodableMap>(value);
}

const EncodableValue* FindArg(const EncodableMap* map, const char* key) {
  if (map == nullptr) return nullptr;
  auto it = map->find(EncodableValue(std::string(key)));
  if (it == map->end()) return nullptr;
  return &it->second;
}

bool GetIntArg(const EncodableMap* map, const char* key, int* out) {
  const EncodableValue* v = FindArg(map, key);
  if (v == nullptr) return false;
  if (const auto* i32 = std::get_if<int32_t>(v)) {
    *out = *i32;
    return true;
  }
  if (const auto* i64 = std::get_if<int64_t>(v)) {
    *out = static_cast<int>(*i64);
    return true;
  }
  if (const auto* d = std::get_if<double>(v)) {
    *out = static_cast<int>(std::llround(*d));
    return true;
  }
  return false;
}

bool GetDoubleArg(const EncodableMap* map, const char* key, double* out) {
  const EncodableValue* v = FindArg(map, key);
  if (v == nullptr) return false;
  if (const auto* d = std::get_if<double>(v)) {
    *out = *d;
    return true;
  }
  if (const auto* i32 = std::get_if<int32_t>(v)) {
    *out = static_cast<double>(*i32);
    return true;
  }
  if (const auto* i64 = std::get_if<int64_t>(v)) {
    *out = static_cast<double>(*i64);
    return true;
  }
  return false;
}

bool GetBoolArg(const EncodableMap* map, const char* key, bool* out) {
  const EncodableValue* v = FindArg(map, key);
  if (v == nullptr) return false;
  if (const auto* b = std::get_if<bool>(v)) {
    *out = *b;
    return true;
  }
  return false;
}

bool GetStringArg(const EncodableMap* map, const char* key, std::string* out) {
  const EncodableValue* v = FindArg(map, key);
  if (v == nullptr) return false;
  if (const auto* s = std::get_if<std::string>(v)) {
    *out = *s;
    return true;
  }
  return false;
}

// ---------------------------------------------------------------------------
// Displays
// ---------------------------------------------------------------------------

struct DisplayInfo {
  int id = 0;             // 0-based index in EnumDisplayMonitors order
  std::string name;       // friendly name when available, else "Display N"
  std::wstring device;    // e.g. \\.\DISPLAY1
  int x = 0;              // virtual-desktop coordinates (can be negative)
  int y = 0;
  int width = 0;
  int height = 0;
  bool primary = false;
};

BOOL CALLBACK EnumMonitorsProc(HMONITOR monitor, HDC, LPRECT,
                               LPARAM lparam) {
  auto* displays = reinterpret_cast<std::vector<DisplayInfo>*>(lparam);
  MONITORINFOEXW info{};
  info.cbSize = sizeof(info);
  if (!::GetMonitorInfoW(monitor, &info)) return TRUE;

  DisplayInfo d;
  d.id = static_cast<int>(displays->size());
  d.device = info.szDevice;
  d.x = info.rcMonitor.left;
  d.y = info.rcMonitor.top;
  d.width = info.rcMonitor.right - info.rcMonitor.left;
  d.height = info.rcMonitor.bottom - info.rcMonitor.top;
  d.primary = (info.dwFlags & MONITORINFOF_PRIMARY) != 0;

  // Friendly name, e.g. "Generic PnP Monitor". Fall back to "Display N".
  DISPLAY_DEVICEW device{};
  device.cb = sizeof(device);
  if (::EnumDisplayDevicesW(info.szDevice, 0, &device, 0) &&
      device.DeviceString[0] != L'\0') {
    d.name = WideToUtf8(device.DeviceString);
  } else {
    d.name = "Display " + std::to_string(d.id + 1);
  }
  displays->push_back(std::move(d));
  return TRUE;
}

std::vector<DisplayInfo> EnumerateDisplays() {
  std::vector<DisplayInfo> displays;
  ::EnumDisplayMonitors(nullptr, nullptr, &EnumMonitorsProc,
                        reinterpret_cast<LPARAM>(&displays));
  // Friendly names often repeat ("Generic PnP Monitor" twice); make
  // duplicates distinguishable in the Dart device list.
  for (DisplayInfo& d : displays) {
    int same_name = 0;
    for (const DisplayInfo& other : displays) {
      if (other.name == d.name) ++same_name;
    }
    if (same_name > 1) {
      d.name += " (Display " + std::to_string(d.id + 1) + ")";
    }
  }
  return displays;
}

EncodableValue DisplaysToEncodable(const std::vector<DisplayInfo>& displays) {
  EncodableList list;
  list.reserve(displays.size());
  for (const DisplayInfo& d : displays) {
    EncodableMap map;
    map[EncodableValue(std::string("id"))] = EncodableValue(static_cast<int32_t>(d.id));
    map[EncodableValue(std::string("name"))] = EncodableValue(d.name);
    map[EncodableValue(std::string("width"))] =
        EncodableValue(static_cast<int32_t>(d.width));
    map[EncodableValue(std::string("height"))] =
        EncodableValue(static_cast<int32_t>(d.height));
    map[EncodableValue(std::string("x"))] = EncodableValue(static_cast<int32_t>(d.x));
    map[EncodableValue(std::string("y"))] = EncodableValue(static_cast<int32_t>(d.y));
    map[EncodableValue(std::string("primary"))] = EncodableValue(d.primary);
    list.push_back(EncodableValue(std::move(map)));
  }
  return EncodableValue(std::move(list));
}

// ---------------------------------------------------------------------------
// Global state (process lifetime; intentionally never destroyed so capture
// threads can never touch freed state during shutdown races).
// ---------------------------------------------------------------------------

struct NexaState {
  HWND hwnd = nullptr;
  HWND message_window = nullptr;  // hidden HWND_MESSAGE window, UI thread
  std::unique_ptr<flutter::MethodChannel<EncodableValue>> method_channel;
  std::unique_ptr<flutter::EventChannel<EncodableValue>> event_channel;

  std::mutex sink_mutex;
  std::unique_ptr<flutter::EventSink<EncodableValue>> event_sink;
  std::atomic<bool> has_listener{false};

  // Capture configuration, written from the UI thread, read by threads.
  std::atomic<int> quality{80};       // JPEG quality 10..100
  std::atomic<int> fps{30};           // 1..60
  std::atomic<int> scale_milli{1000}; // scale * 1000; 1000 = original size
  std::atomic<bool> force_frame{false};  // re-send cached frame (quality)

  std::atomic<bool> capturing{false};
  std::thread capture_thread;
  std::atomic<bool> audio_capturing{false};
  std::thread audio_thread;
  std::mutex capture_mutex;  // serialises start/stop from the UI thread

  // Playback (waveOut).
  std::mutex playback_mutex;
  std::condition_variable playback_cv;
  std::deque<std::vector<uint8_t>> playback_queue;
  std::thread playback_thread;
  std::atomic<bool> playing{false};
  HWAVEOUT wave_out = nullptr;
  int playback_rate = kAudioSampleRate;
  int playback_channels = kAudioChannels;
  std::mutex wave_mutex;  // guards wave_out calls vs. the playback thread
};

NexaState& State() {
  static NexaState* state = new NexaState();  // leaked on purpose
  return *state;
}

// Events are produced on capture/audio threads but an EventSink must be
// used on the platform thread. Post the value to a hidden message-only
// window created on the UI thread; its window procedure does the send.
LRESULT CALLBACK MessageWindowProc(HWND hwnd, UINT message, WPARAM wparam,
                                   LPARAM lparam) {
  if (message == kEventMessage) {
    std::unique_ptr<EncodableValue> value(
        reinterpret_cast<EncodableValue*>(lparam));
    NexaState& state = State();
    std::lock_guard<std::mutex> lock(state.sink_mutex);
    if (state.event_sink && value) {
      state.event_sink->Success(*value);
    }
    return 0;
  }
  return ::DefWindowProcW(hwnd, message, wparam, lparam);
}

void SendEvent(EncodableValue value) {
  NexaState& state = State();
  if (!state.has_listener.load()) return;
  HWND target = state.message_window;
  if (target == nullptr) return;
  auto* heap_value = new EncodableValue(std::move(value));
  if (!::PostMessageW(target, kEventMessage, 0,
                      reinterpret_cast<LPARAM>(heap_value))) {
    delete heap_value;  // queue full / window gone: drop the event
  }
}

void SendErrorEvent(const std::string& message) {
  EncodableMap map;
  map[EncodableValue(std::string("kind"))] = EncodableValue(std::string("error"));
  map[EncodableValue(std::string("message"))] = EncodableValue(message);
  SendEvent(EncodableValue(std::move(map)));
}

void SendCaptureStoppedEvent(const std::string& reason) {
  EncodableMap map;
  map[EncodableValue(std::string("kind"))] = EncodableValue(std::string("captureStopped"));
  map[EncodableValue(std::string("reason"))] = EncodableValue(reason);
  SendEvent(EncodableValue(std::move(map)));
}

// ---------------------------------------------------------------------------
// Image helpers: BGRA frame -> optional scale -> JPEG (WIC)
// ---------------------------------------------------------------------------

struct BgraFrame {
  int width = 0;
  int height = 0;
  std::vector<uint8_t> pixels;  // BGRA, stride = width * 4, top-down
};

// Bilinear resize. Only used when scale != 1; scale == 1 keeps the
// original resolution untouched, as required.
BgraFrame ScaleFrame(const BgraFrame& src, double scale) {
  if (scale >= 0.999 && scale <= 1.001) return src;
  BgraFrame dst;
  dst.width = std::max(1, static_cast<int>(std::llround(src.width * scale)));
  dst.height =
      std::max(1, static_cast<int>(std::llround(src.height * scale)));
  dst.pixels.resize(static_cast<size_t>(dst.width) * dst.height * 4);
  const double x_ratio =
      static_cast<double>(src.width) / static_cast<double>(dst.width);
  const double y_ratio =
      static_cast<double>(src.height) / static_cast<double>(dst.height);
  for (int y = 0; y < dst.height; ++y) {
    const double src_y = (y + 0.5) * y_ratio - 0.5;
    const int y0 = std::clamp(static_cast<int>(std::floor(src_y)), 0,
                              src.height - 1);
    const int y1 = std::min(y0 + 1, src.height - 1);
    const double fy = std::clamp(src_y - y0, 0.0, 1.0);
    for (int x = 0; x < dst.width; ++x) {
      const double src_x = (x + 0.5) * x_ratio - 0.5;
      const int x0 = std::clamp(static_cast<int>(std::floor(src_x)), 0,
                                src.width - 1);
      const int x1 = std::min(x0 + 1, src.width - 1);
      const double fx = std::clamp(src_x - x0, 0.0, 1.0);
      const uint8_t* p00 = &src.pixels[(static_cast<size_t>(y0) * src.width + x0) * 4];
      const uint8_t* p10 = &src.pixels[(static_cast<size_t>(y0) * src.width + x1) * 4];
      const uint8_t* p01 = &src.pixels[(static_cast<size_t>(y1) * src.width + x0) * 4];
      const uint8_t* p11 = &src.pixels[(static_cast<size_t>(y1) * src.width + x1) * 4];
      uint8_t* out = &dst.pixels[(static_cast<size_t>(y) * dst.width + x) * 4];
      for (int c = 0; c < 4; ++c) {
        const double top = p00[c] * (1.0 - fx) + p10[c] * fx;
        const double bottom = p01[c] * (1.0 - fx) + p11[c] * fx;
        out[c] = static_cast<uint8_t>(
            std::llround(top * (1.0 - fy) + bottom * fy));
      }
    }
  }
  return dst;
}

// Encodes a BGRA frame as JPEG with the WIC encoder. The factory is
// created once per capture thread and passed in. Returns empty on failure.
std::vector<uint8_t> EncodeJpeg(IWICImagingFactory* factory,
                                const BgraFrame& frame, int quality) {
  std::vector<uint8_t> result;
  if (factory == nullptr || frame.width <= 0 || frame.height <= 0) {
    return result;
  }

  // WIC's JPEG encoder takes 24bppBGR reliably; strip the alpha byte.
  const int stride = frame.width * 3;
  std::vector<uint8_t> bgr(static_cast<size_t>(stride) * frame.height);
  for (size_t i = 0, n = static_cast<size_t>(frame.width) * frame.height;
       i < n; ++i) {
    bgr[i * 3 + 0] = frame.pixels[i * 4 + 0];
    bgr[i * 3 + 1] = frame.pixels[i * 4 + 1];
    bgr[i * 3 + 2] = frame.pixels[i * 4 + 2];
  }

  ComPtr<IStream> stream;
  if (FAILED(::CreateStreamOnHGlobal(nullptr, TRUE, &stream))) return result;

  ComPtr<IWICBitmapEncoder> encoder;
  if (FAILED(factory->CreateEncoder(GUID_ContainerFormatJpeg, nullptr,
                                    &encoder))) {
    return result;
  }
  if (FAILED(encoder->Initialize(stream.Get(),
                                 WICBitmapEncoderNoCache))) {
    return result;
  }

  ComPtr<IWICBitmapFrameEncode> frame_encode;
  ComPtr<IPropertyBag2> properties;
  if (FAILED(encoder->CreateNewFrame(&frame_encode, &properties))) {
    return result;
  }

  // JPEG quality: WIC wants a float in [0.0, 1.0].
  PROPBAG2 option{};
  option.pstrName = const_cast<LPOLESTR>(L"ImageQuality");
  VARIANT value{};
  ::VariantInit(&value);
  value.vt = VT_R4;
  value.fltVal = std::clamp(quality, 1, 100) / 100.0f;
  properties->Write(1, &option, &value);
  ::VariantClear(&value);

  if (FAILED(frame_encode->Initialize(properties.Get()))) return result;
  if (FAILED(frame_encode->SetSize(static_cast<UINT>(frame.width),
                                   static_cast<UINT>(frame.height)))) {
    return result;
  }
  WICPixelFormatGUID format = GUID_WICPixelFormat24bppBGR;
  if (FAILED(frame_encode->SetPixelFormat(&format))) return result;
  if (!::IsEqualGUID(format, GUID_WICPixelFormat24bppBGR)) {
    return result;  // encoder refused our format; do not write garbage
  }
  if (FAILED(frame_encode->WritePixels(
          static_cast<UINT>(frame.height), static_cast<UINT>(stride),
          static_cast<UINT>(bgr.size()), bgr.data()))) {
    return result;
  }
  if (FAILED(frame_encode->Commit())) return result;
  if (FAILED(encoder->Commit())) return result;

  HGLOBAL memory = nullptr;
  if (FAILED(::GetHGlobalFromStream(stream.Get(), &memory)) ||
      memory == nullptr) {
    return result;
  }
  const SIZE_T size = ::GlobalSize(memory);
  const void* data = ::GlobalLock(memory);
  if (data != nullptr && size > 0) {
    const auto* bytes = static_cast<const uint8_t*>(data);
    result.assign(bytes, bytes + size);
  }
  if (data != nullptr) ::GlobalUnlock(memory);
  return result;
}

void SendVideoEvent(IWICImagingFactory* factory, int display_id,
                    const BgraFrame& frame) {
  NexaState& state = State();
  if (!state.has_listener.load()) return;
  const double scale = state.scale_milli.load() / 1000.0;
  BgraFrame scaled_storage;
  const BgraFrame* scaled_ptr = &frame;  // scale == 1: original size
  if (scale < 0.999 || scale > 1.001) {
    scaled_storage = ScaleFrame(frame, scale);
    scaled_ptr = &scaled_storage;
  }
  const BgraFrame& scaled = *scaled_ptr;
  std::vector<uint8_t> jpeg =
      EncodeJpeg(factory, scaled, state.quality.load());
  if (jpeg.empty()) return;

  EncodableMap map;
  map[EncodableValue(std::string("kind"))] = EncodableValue(std::string("video"));
  map[EncodableValue(std::string("displayId"))] =
      EncodableValue(static_cast<int32_t>(display_id));
  map[EncodableValue(std::string("width"))] =
      EncodableValue(static_cast<int32_t>(scaled.width));
  map[EncodableValue(std::string("height"))] =
      EncodableValue(static_cast<int32_t>(scaled.height));
  map[EncodableValue(std::string("jpeg"))] = EncodableValue(std::move(jpeg));
  SendEvent(EncodableValue(std::move(map)));
}

// ---------------------------------------------------------------------------
// Cursor drawing for DXGI frames.
// Desktop Duplication does not bake the cursor into the texture; it is
// reported separately (position + shape). We composite it ourselves so
// the cursor is visible in the shared picture.
// ---------------------------------------------------------------------------

struct PointerShape {
  std::vector<uint8_t> buffer;
  DXGI_OUTDUPL_POINTER_SHAPE_INFO info{};
  bool valid = false;
};

void DrawPointerShape(BgraFrame* frame, const PointerShape& shape,
                      int pos_x, int pos_y) {
  if (!shape.valid || shape.buffer.empty()) return;
  const int shape_w = static_cast<int>(shape.info.Width);
  int shape_h = static_cast<int>(shape.info.Height);
  const int pitch = static_cast<int>(shape.info.Pitch);
  if (shape_w <= 0 || shape_h <= 0 || pitch <= 0) return;

  if (shape.info.Type == DXGI_OUTDUPL_POINTER_SHAPE_TYPE_MONOCHROME) {
    // Height covers both masks: AND mask first, XOR mask second, 1 bpp.
    shape_h /= 2;
    for (int y = 0; y < shape_h; ++y) {
      const int dy = pos_y + y;
      if (dy < 0 || dy >= frame->height) continue;
      for (int x = 0; x < shape_w; ++x) {
        const int dx = pos_x + x;
        if (dx < 0 || dx >= frame->width) continue;
        const size_t and_index =
            static_cast<size_t>(y) * pitch + (x / 8);
        const size_t xor_index =
            static_cast<size_t>(y + shape_h) * pitch + (x / 8);
        if (xor_index >= shape.buffer.size()) continue;
        const int bit = 7 - (x % 8);
        const bool and_bit = (shape.buffer[and_index] >> bit) & 1;
        const bool xor_bit = (shape.buffer[xor_index] >> bit) & 1;
        uint8_t* px =
            &frame->pixels[(static_cast<size_t>(dy) * frame->width + dx) * 4];
        if (!and_bit && !xor_bit) {
          px[0] = px[1] = px[2] = 0;  // black
        } else if (!and_bit && xor_bit) {
          px[0] = px[1] = px[2] = 255;  // white
        } else if (and_bit && xor_bit) {
          px[0] = static_cast<uint8_t>(~px[0]);  // invert
          px[1] = static_cast<uint8_t>(~px[1]);
          px[2] = static_cast<uint8_t>(~px[2]);
        }
        // and=1, xor=0: transparent, leave the pixel alone.
        px[3] = 255;
      }
    }
    return;
  }

  // COLOR and MASKED_COLOR: 32bpp BGRA rows.
  for (int y = 0; y < shape_h; ++y) {
    const int dy = pos_y + y;
    if (dy < 0 || dy >= frame->height) continue;
    const size_t row = static_cast<size_t>(y) * pitch;
    if (row >= shape.buffer.size()) break;
    for (int x = 0; x < shape_w; ++x) {
      const int dx = pos_x + x;
      if (dx < 0 || dx >= frame->width) continue;
      const size_t src_index = row + static_cast<size_t>(x) * 4;
      if (src_index + 3 >= shape.buffer.size()) break;
      const uint8_t* src = &shape.buffer[src_index];
      uint8_t* px =
          &frame->pixels[(static_cast<size_t>(dy) * frame->width + dx) * 4];
      if (shape.info.Type ==
          DXGI_OUTDUPL_POINTER_SHAPE_TYPE_MASKED_COLOR) {
        if (src[3] == 0xFF) {
          px[0] = static_cast<uint8_t>(px[0] ^ src[0]);
          px[1] = static_cast<uint8_t>(px[1] ^ src[1]);
          px[2] = static_cast<uint8_t>(px[2] ^ src[2]);
        } else if (src[3] == 0x00) {
          px[0] = src[0];
          px[1] = src[1];
          px[2] = src[2];
        }
      } else {  // COLOR: normal alpha blend
        const int alpha = src[3];
        if (alpha == 0) continue;
        if (alpha == 255) {
          px[0] = src[0];
          px[1] = src[1];
          px[2] = src[2];
        } else {
          px[0] = static_cast<uint8_t>(
              (src[0] * alpha + px[0] * (255 - alpha)) / 255);
          px[1] = static_cast<uint8_t>(
              (src[1] * alpha + px[1] * (255 - alpha)) / 255);
          px[2] = static_cast<uint8_t>(
              (src[2] * alpha + px[2] * (255 - alpha)) / 255);
        }
      }
      px[3] = 255;
    }
  }
}

// ---------------------------------------------------------------------------
// GDI fallback capture for one display (BitBlt + cursor via DrawIconEx).
// ---------------------------------------------------------------------------

bool CaptureDisplayGdi(const DisplayInfo& display, BgraFrame* out) {
  HDC screen_dc = ::GetDC(nullptr);
  if (screen_dc == nullptr) return false;
  HDC memory_dc = ::CreateCompatibleDC(screen_dc);
  HBITMAP bitmap = ::CreateCompatibleBitmap(screen_dc, display.width,
                                            display.height);
  bool ok = false;
  if (memory_dc != nullptr && bitmap != nullptr) {
    HGDIOBJ old = ::SelectObject(memory_dc, bitmap);
    if (::BitBlt(memory_dc, 0, 0, display.width, display.height, screen_dc,
                 display.x, display.y, SRCCOPY | CAPTUREBLT)) {
      // BitBlt does not include the cursor; draw it on top.
      CURSORINFO cursor{};
      cursor.cbSize = sizeof(cursor);
      if (::GetCursorInfo(&cursor) &&
          (cursor.flags & CURSOR_SHOWING) != 0 &&
          cursor.hCursor != nullptr) {
        ICONINFO icon_info{};
        int hot_x = 0;
        int hot_y = 0;
        if (::GetIconInfo(cursor.hCursor, &icon_info)) {
          hot_x = static_cast<int>(icon_info.xHotspot);
          hot_y = static_cast<int>(icon_info.yHotspot);
          if (icon_info.hbmMask != nullptr) ::DeleteObject(icon_info.hbmMask);
          if (icon_info.hbmColor != nullptr) {
            ::DeleteObject(icon_info.hbmColor);
          }
        }
        ::DrawIconEx(memory_dc, cursor.ptScreenPos.x - display.x - hot_x,
                     cursor.ptScreenPos.y - display.y - hot_y,
                     cursor.hCursor, 0, 0, 0, nullptr, DI_NORMAL);
      }

      ::SelectObject(memory_dc, old);
      old = nullptr;
      BITMAPINFO bmi{};
      bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
      bmi.bmiHeader.biWidth = display.width;
      bmi.bmiHeader.biHeight = -display.height;  // top-down
      bmi.bmiHeader.biPlanes = 1;
      bmi.bmiHeader.biBitCount = 32;
      bmi.bmiHeader.biCompression = BI_RGB;
      out->width = display.width;
      out->height = display.height;
      out->pixels.resize(static_cast<size_t>(display.width) *
                         display.height * 4);
      ok = ::GetDIBits(memory_dc, bitmap, 0,
                       static_cast<UINT>(display.height),
                       out->pixels.data(), &bmi, DIB_RGB_COLORS) != 0;
    }
    if (old != nullptr) ::SelectObject(memory_dc, old);
  }
  if (bitmap != nullptr) ::DeleteObject(bitmap);
  if (memory_dc != nullptr) ::DeleteDC(memory_dc);
  ::ReleaseDC(nullptr, screen_dc);
  return ok;
}

// ---------------------------------------------------------------------------
// DXGI Desktop Duplication capture thread (all monitors).
// ---------------------------------------------------------------------------

struct DuplicatedOutput {
  int display_id = 0;
  RECT coords{};
  ComPtr<IDXGIOutputDuplication> duplication;
  ComPtr<ID3D11Texture2D> staging;
  PointerShape pointer;
  BgraFrame cached;      // last frame, for re-send after a quality change
  bool has_cached = false;
};

struct DxgiCapture {
  ComPtr<ID3D11Device> device;
  ComPtr<ID3D11DeviceContext> context;
  std::vector<DuplicatedOutput> outputs;
  std::vector<DisplayInfo> gdi_displays;  // monitors DXGI could not take
};

// Builds duplications for every output. Monitors that DXGI refuses
// (driver, session, ...) are put in gdi_displays so they are still
// shared through the GDI fallback. Returns false only when no display
// can be captured at all.
bool InitDxgiCapture(DxgiCapture* capture) {
  capture->outputs.clear();
  capture->gdi_displays.clear();

  const std::vector<DisplayInfo> displays = EnumerateDisplays();
  if (displays.empty()) return false;

  if (!capture->device) {
    const D3D_FEATURE_LEVEL levels[] = {D3D_FEATURE_LEVEL_11_1,
                                        D3D_FEATURE_LEVEL_11_0,
                                        D3D_FEATURE_LEVEL_10_1,
                                        D3D_FEATURE_LEVEL_10_0};
    D3D_FEATURE_LEVEL chosen{};
    HRESULT hr = ::D3D11CreateDevice(
        nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr,
        D3D11_CREATE_DEVICE_BGRA_SUPPORT, levels,
        static_cast<UINT>(std::size(levels)), D3D11_SDK_VERSION,
        &capture->device, &chosen, &capture->context);
    if (FAILED(hr)) {
      // No usable GPU (VM, remote session): everything via GDI.
      capture->gdi_displays = displays;
      return true;
    }
  }

  ComPtr<IDXGIDevice> dxgi_device;
  ComPtr<IDXGIAdapter> adapter;
  if (FAILED(capture->device.As(&dxgi_device)) ||
      FAILED(dxgi_device->GetAdapter(&adapter))) {
    capture->gdi_displays = displays;
    return true;
  }

  std::vector<bool> covered(displays.size(), false);
  for (UINT index = 0;; ++index) {
    ComPtr<IDXGIOutput> output;
    if (adapter->EnumOutputs(index, &output) == DXGI_ERROR_NOT_FOUND) break;
    if (!output) continue;

    DXGI_OUTPUT_DESC desc{};
    if (FAILED(output->GetDesc(&desc)) || !desc.AttachedToDesktop) continue;

    // Match the DXGI output to a monitor by desktop coordinates; the
    // enumeration orders of DXGI and EnumDisplayMonitors can differ.
    int display_id = -1;
    for (const DisplayInfo& d : displays) {
      if (d.x == desc.DesktopCoordinates.left &&
          d.y == desc.DesktopCoordinates.top &&
          d.width == desc.DesktopCoordinates.right -
                         desc.DesktopCoordinates.left &&
          d.height == desc.DesktopCoordinates.bottom -
                          desc.DesktopCoordinates.top) {
        display_id = d.id;
        break;
      }
    }
    if (display_id < 0) continue;

    ComPtr<IDXGIOutput1> output1;
    ComPtr<IDXGIOutputDuplication> duplication;
    if (FAILED(output.As(&output1)) ||
        FAILED(output1->DuplicateOutput(capture->device.Get(),
                                        &duplication)) ||
        !duplication) {
      continue;  // this monitor falls back to GDI below
    }

    DuplicatedOutput entry;
    entry.display_id = display_id;
    entry.coords = desc.DesktopCoordinates;
    entry.duplication = duplication;
    capture->outputs.push_back(std::move(entry));
    covered[static_cast<size_t>(display_id)] = true;
  }

  for (const DisplayInfo& d : displays) {
    if (!covered[static_cast<size_t>(d.id)]) {
      capture->gdi_displays.push_back(d);
    }
  }
  return !capture->outputs.empty() || !capture->gdi_displays.empty();
}

// Copies one acquired DXGI frame into a CPU BGRA buffer.
// The caller must still call duplication->ReleaseFrame().
bool CopyDxgiFrame(DxgiCapture* capture, DuplicatedOutput* output,
                   IDXGIResource* resource, BgraFrame* out) {
  ComPtr<ID3D11Texture2D> texture;
  if (FAILED(resource->QueryInterface(IID_PPV_ARGS(&texture))) || !texture) {
    return false;
  }
  D3D11_TEXTURE2D_DESC desc{};
  texture->GetDesc(&desc);

  if (output->staging) {
    D3D11_TEXTURE2D_DESC existing{};
    output->staging->GetDesc(&existing);
    if (existing.Width != desc.Width || existing.Height != desc.Height ||
        existing.Format != desc.Format) {
      output->staging.Reset();
    }
  }
  if (!output->staging) {
    D3D11_TEXTURE2D_DESC staging_desc = desc;
    staging_desc.Usage = D3D11_USAGE_STAGING;
    staging_desc.BindFlags = 0;
    staging_desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    staging_desc.MiscFlags = 0;
    if (FAILED(capture->device->CreateTexture2D(&staging_desc, nullptr,
                                                &output->staging))) {
      return false;
    }
  }

  capture->context->CopyResource(output->staging.Get(), texture.Get());
  D3D11_MAPPED_SUBRESOURCE mapped{};
  if (FAILED(capture->context->Map(output->staging.Get(), 0,
                                   D3D11_MAP_READ, 0, &mapped))) {
    return false;
  }
  out->width = static_cast<int>(desc.Width);
  out->height = static_cast<int>(desc.Height);
  out->pixels.resize(static_cast<size_t>(out->width) * out->height * 4);
  const auto* src = static_cast<const uint8_t*>(mapped.pData);
  const size_t row_bytes = static_cast<size_t>(out->width) * 4;
  for (int y = 0; y < out->height; ++y) {
    std::memcpy(&out->pixels[static_cast<size_t>(y) * row_bytes],
                src + static_cast<size_t>(y) * mapped.RowPitch, row_bytes);
  }
  capture->context->Unmap(output->staging.Get(), 0);
  return true;
}

void CaptureThreadMain() {
  NexaState& state = State();
  const HRESULT com_hr =
      ::CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  struct ComGuard {
    HRESULT hr;
    ~ComGuard() {
      if (SUCCEEDED(hr)) ::CoUninitialize();
    }
  } com_guard{com_hr};

  ComPtr<IWICImagingFactory> wic_factory;
  ::CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                     CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wic_factory));
  if (!wic_factory) {
    SendErrorEvent("JPEG encoder (WIC) could not be created");
    SendCaptureStoppedEvent("wic_unavailable");
    state.capturing.store(false);
    return;
  }

  DxgiCapture capture;
  if (!InitDxgiCapture(&capture)) {
    SendErrorEvent("No display could be captured");
    SendCaptureStoppedEvent("no_display");
    state.capturing.store(false);
    return;
  }
  if (!capture.gdi_displays.empty() && capture.outputs.empty()) {
    SendErrorEvent(
        "DXGI capture unavailable, using GDI fallback (slower)");
  }

  int consecutive_failures = 0;
  auto next_tick = std::chrono::steady_clock::now();

  while (state.capturing.load()) {
    const int fps = std::clamp(state.fps.load(), 1, 60);
    const auto interval = std::chrono::milliseconds(1000 / fps);
    next_tick += interval;
    const auto now = std::chrono::steady_clock::now();
    if (next_tick < now) next_tick = now;  // fell behind: do not burst
    std::this_thread::sleep_until(next_tick);
    if (!state.capturing.load()) break;

    const bool force = state.force_frame.exchange(false);
    bool access_lost = false;

    for (DuplicatedOutput& output : capture.outputs) {
      if (!state.capturing.load()) break;
      DXGI_OUTDUPL_FRAME_INFO frame_info{};
      ComPtr<IDXGIResource> resource;
      // Timeout 0: the fps throttle above paces us; a timeout here just
      // means "screen unchanged", so nothing is sent for this monitor.
      const HRESULT hr = output.duplication->AcquireNextFrame(
          0, &frame_info, &resource);
      if (hr == DXGI_ERROR_WAIT_TIMEOUT) {
        if (force && output.has_cached) {
          SendVideoEvent(wic_factory.Get(), output.display_id,
                         output.cached);
        }
        continue;
      }
      if (FAILED(hr) || !resource) {
        if (hr == DXGI_ERROR_ACCESS_LOST ||
            hr == DXGI_ERROR_INVALID_CALL ||
            hr == DXGI_ERROR_SESSION_DISCONNECTED) {
          access_lost = true;
        }
        continue;
      }

      BgraFrame frame;
      const bool copied =
          CopyDxgiFrame(&capture, &output, resource.Get(), &frame);

      // Cursor shape arrives only when it changes; cache it.
      if (frame_info.PointerShapeBufferSize > 0) {
        output.pointer.buffer.resize(frame_info.PointerShapeBufferSize);
        UINT required = 0;
        DXGI_OUTDUPL_POINTER_SHAPE_INFO shape_info{};
        if (SUCCEEDED(output.duplication->GetFramePointerShape(
                frame_info.PointerShapeBufferSize,
                output.pointer.buffer.data(), &required, &shape_info))) {
          output.pointer.info = shape_info;
          output.pointer.valid = true;
        }
      }
      output.duplication->ReleaseFrame();

      if (!copied) continue;
      if (frame_info.PointerPosition.Visible) {
        DrawPointerShape(&frame, output.pointer,
                         frame_info.PointerPosition.Position.x,
                         frame_info.PointerPosition.Position.y);
      }
      output.cached = frame;
      output.has_cached = true;
      SendVideoEvent(wic_factory.Get(), output.display_id, frame);
    }

    // Monitors DXGI could not take: GDI every tick (no change detection,
    // so these always send at the chosen fps).
    for (const DisplayInfo& display : capture.gdi_displays) {
      if (!state.capturing.load()) break;
      BgraFrame frame;
      if (CaptureDisplayGdi(display, &frame)) {
        SendVideoEvent(wic_factory.Get(), display.id, frame);
      }
    }

    if (access_lost) {
      // Display mode change, UAC secure desktop, lock screen, driver
      // reset... Tear the duplications down and rebuild them.
      capture.outputs.clear();
      capture.gdi_displays.clear();
      std::this_thread::sleep_for(std::chrono::milliseconds(500));
      if (!state.capturing.load()) break;
      if (InitDxgiCapture(&capture) &&
          (!capture.outputs.empty() || !capture.gdi_displays.empty())) {
        consecutive_failures = 0;
      } else if (++consecutive_failures >= 10) {
        SendErrorEvent("Screen capture was lost and could not restart");
        SendCaptureStoppedEvent("access_lost");
        state.capturing.store(false);
        break;
      }
    }
  }

  capture.outputs.clear();
  capture.gdi_displays.clear();
  wic_factory.Reset();
}

// ---------------------------------------------------------------------------
// WASAPI loopback capture (system sound) -> PCM16 48 kHz stereo events.
// ---------------------------------------------------------------------------

// Converts one packet of the device mix format to stereo float frames.
void ConvertToStereoFloat(const uint8_t* data, UINT32 frames,
                          const WAVEFORMATEX* format, bool silent,
                          std::vector<float>* out_stereo) {
  out_stereo->clear();
  out_stereo->reserve(static_cast<size_t>(frames) * 2);
  const int channels = std::max(1, static_cast<int>(format->nChannels));
  const int bits = format->wBitsPerSample;
  const int bytes_per_sample = std::max(1, bits / 8);

  WORD format_tag = format->wFormatTag;
  if (format_tag == WAVE_FORMAT_EXTENSIBLE &&
      format->cbSize >= sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX)) {
    const auto* ext =
        reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(format);
    // First DWORD of the sub-format GUID: 1 = PCM, 3 = IEEE float.
    format_tag = static_cast<WORD>(ext->SubFormat.Data1);
  }
  const bool is_float = format_tag == WAVE_FORMAT_IEEE_FLOAT;

  for (UINT32 i = 0; i < frames; ++i) {
    float left = 0.0f;
    float right = 0.0f;
    if (!silent && data != nullptr) {
      for (int ch = 0; ch < std::min(channels, 2); ++ch) {
        const uint8_t* sample =
            data + (static_cast<size_t>(i) * channels + ch) *
                       bytes_per_sample;
        float value = 0.0f;
        if (is_float && bits == 32) {
          std::memcpy(&value, sample, sizeof(value));
        } else if (bits == 16) {
          int16_t v = 0;
          std::memcpy(&v, sample, sizeof(v));
          value = v / 32768.0f;
        } else if (bits == 32) {
          int32_t v = 0;
          std::memcpy(&v, sample, sizeof(v));
          value = static_cast<float>(v / 2147483648.0);
        } else if (bits == 24) {
          int32_t v = sample[0] | (sample[1] << 8) | (sample[2] << 16);
          if (v & 0x800000) v |= ~0xFFFFFF;
          value = static_cast<float>(v / 8388608.0);
        } else if (bits == 8) {
          value = (static_cast<int>(sample[0]) - 128) / 128.0f;
        }
        if (ch == 0) {
          left = value;
        } else {
          right = value;
        }
      }
      if (channels == 1) right = left;
    }
    out_stereo->push_back(left);
    out_stereo->push_back(right);
  }
}

void AudioCaptureThreadMain() {
  NexaState& state = State();
  const HRESULT com_hr = ::CoInitializeEx(nullptr, COINIT_MULTITHREADED);

  DWORD task_index = 0;
  HANDLE mmcss = ::AvSetMmThreadCharacteristicsW(L"Audio", &task_index);
  // Declared before every ComPtr below, so it destructs after them:
  // COM objects are released first, then the apartment is closed.
  struct AudioGuard {
    HRESULT hr;
    HANDLE mmcss;
    ~AudioGuard() {
      if (mmcss != nullptr) ::AvRevertMmThreadCharacteristics(mmcss);
      if (SUCCEEDED(hr)) ::CoUninitialize();
    }
  } audio_guard{com_hr, mmcss};

  auto fail = [&](const char* message) {
    SendErrorEvent(message);
    state.audio_capturing.store(false);
  };

  ComPtr<IMMDeviceEnumerator> enumerator;
  if (FAILED(::CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                CLSCTX_ALL, IID_PPV_ARGS(&enumerator)))) {
    fail("Audio device enumerator could not be created");
    return;
  }
  ComPtr<IMMDevice> device;
  if (FAILED(enumerator->GetDefaultAudioEndpoint(eRender, eConsole,
                                                 &device)) ||
      !device) {
    fail("No default audio output device for loopback capture");
    return;
  }
  ComPtr<IAudioClient> client;
  if (FAILED(device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                              &client)) ||
      !client) {
    fail("Audio client could not be activated");
    return;
  }

  WAVEFORMATEX* mix_format = nullptr;
  if (FAILED(client->GetMixFormat(&mix_format)) || mix_format == nullptr) {
    fail("Audio mix format could not be read");
    return;
  }
  // Own copy so the format survives CoTaskMemFree below.
  std::vector<uint8_t> format_bytes(
      sizeof(WAVEFORMATEX) + mix_format->cbSize);
  std::memcpy(format_bytes.data(), mix_format, format_bytes.size());
  const auto* format =
      reinterpret_cast<const WAVEFORMATEX*>(format_bytes.data());
  const int device_rate = static_cast<int>(format->nSamplesPerSec);
  ::CoTaskMemFree(mix_format);

  // 100 ms buffer, event-driven loopback.
  if (FAILED(client->Initialize(
          AUDCLNT_SHAREMODE_SHARED,
          AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK,
          1000000, 0, format, nullptr))) {
    fail("WASAPI loopback could not be initialised");
    return;
  }
  HANDLE buffer_event = ::CreateEventW(nullptr, FALSE, FALSE, nullptr);
  if (buffer_event == nullptr ||
      FAILED(client->SetEventHandle(buffer_event))) {
    if (buffer_event != nullptr) ::CloseHandle(buffer_event);
    fail("WASAPI loopback event could not be set");
    return;
  }
  ComPtr<IAudioCaptureClient> capture_client;
  if (FAILED(client->GetService(IID_PPV_ARGS(&capture_client))) ||
      !capture_client) {
    ::CloseHandle(buffer_event);
    fail("WASAPI capture service could not be obtained");
    return;
  }
  if (FAILED(client->Start())) {
    ::CloseHandle(buffer_event);
    fail("WASAPI loopback could not be started");
    return;
  }

  // Linear resampler state (device rate -> 48 kHz), kept across packets
  // so there are no clicks at packet boundaries.
  const double step =
      static_cast<double>(device_rate) / kAudioSampleRate;
  double resample_pos = 0.0;
  float prev_left = 0.0f;
  float prev_right = 0.0f;
  bool have_prev = false;

  std::vector<uint8_t> chunk;  // PCM16 bytes waiting to be sent
  chunk.reserve(8192);
  std::vector<float> stereo;
  constexpr size_t kChunkBytes = 3840;  // 20 ms of 48 kHz stereo PCM16

  auto emit_sample = [&](float left, float right) {
    auto to_pcm16 = [](float v) {
      const float clamped = std::clamp(v, -1.0f, 1.0f);
      return static_cast<int16_t>(std::lround(clamped * 32767.0f));
    };
    const int16_t l = to_pcm16(left);
    const int16_t r = to_pcm16(right);
    chunk.push_back(static_cast<uint8_t>(l & 0xFF));
    chunk.push_back(static_cast<uint8_t>((l >> 8) & 0xFF));
    chunk.push_back(static_cast<uint8_t>(r & 0xFF));
    chunk.push_back(static_cast<uint8_t>((r >> 8) & 0xFF));
    if (chunk.size() >= kChunkBytes) {
      EncodableMap map;
      map[EncodableValue(std::string("kind"))] = EncodableValue(std::string("audio"));
      map[EncodableValue(std::string("pcm"))] = EncodableValue(std::move(chunk));
      map[EncodableValue(std::string("sampleRate"))] =
          EncodableValue(static_cast<int32_t>(kAudioSampleRate));
      map[EncodableValue(std::string("channels"))] =
          EncodableValue(static_cast<int32_t>(kAudioChannels));
      SendEvent(EncodableValue(std::move(map)));
      chunk.clear();
      chunk.reserve(8192);
    }
  };

  while (state.audio_capturing.load()) {
    const DWORD wait = ::WaitForSingleObject(buffer_event, 100);
    if (!state.audio_capturing.load()) break;
    if (wait != WAIT_OBJECT_0) continue;

    UINT32 packet_frames = 0;
    while (state.audio_capturing.load() &&
           SUCCEEDED(capture_client->GetNextPacketSize(&packet_frames)) &&
           packet_frames > 0) {
      BYTE* data = nullptr;
      UINT32 frames = 0;
      DWORD flags = 0;
      if (FAILED(capture_client->GetBuffer(&data, &frames, &flags,
                                           nullptr, nullptr))) {
        break;
      }
      const bool silent =
          (flags & AUDCLNT_BUFFERFLAGS_SILENT) != 0 || data == nullptr;
      ConvertToStereoFloat(data, frames, format, silent, &stereo);
      capture_client->ReleaseBuffer(frames);

      for (size_t i = 0; i + 1 < stereo.size(); i += 2) {
        const float left = stereo[i];
        const float right = stereo[i + 1];
        if (!have_prev) {
          prev_left = left;
          prev_right = right;
          have_prev = true;
          continue;
        }
        while (resample_pos < 1.0) {
          emit_sample(
              prev_left + (left - prev_left) *
                              static_cast<float>(resample_pos),
              prev_right + (right - prev_right) *
                               static_cast<float>(resample_pos));
          resample_pos += step;
        }
        resample_pos -= 1.0;
        prev_left = left;
        prev_right = right;
      }
    }
  }

  client->Stop();
  ::CloseHandle(buffer_event);
}

// ---------------------------------------------------------------------------
// Playback of PCM16 fed from Dart (waveOut).
// ---------------------------------------------------------------------------

void PlaybackThreadMain() {
  NexaState& state = State();
  while (state.playing.load()) {
    std::vector<uint8_t> data;
    {
      std::unique_lock<std::mutex> lock(state.playback_mutex);
      state.playback_cv.wait(lock, [&] {
        return !state.playing.load() || !state.playback_queue.empty();
      });
      if (!state.playing.load()) break;
      if (state.playback_queue.empty()) continue;
      data = std::move(state.playback_queue.front());
      state.playback_queue.pop_front();
    }
    if (data.empty()) continue;

    WAVEHDR header{};
    header.lpData = reinterpret_cast<LPSTR>(data.data());
    header.dwBufferLength = static_cast<DWORD>(data.size());

    bool queued = false;
    {
      std::lock_guard<std::mutex> wave_lock(state.wave_mutex);
      if (state.playing.load() && state.wave_out != nullptr &&
          ::waveOutPrepareHeader(state.wave_out, &header,
                                 sizeof(header)) == MMSYSERR_NOERROR) {
        queued = ::waveOutWrite(state.wave_out, &header, sizeof(header)) ==
                 MMSYSERR_NOERROR;
        if (!queued) {
          ::waveOutUnprepareHeader(state.wave_out, &header, sizeof(header));
        }
      }
    }
    if (!queued) continue;

    while (state.playing.load() &&
           (header.dwFlags & WHDR_DONE) == 0) {
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    // Wait for the header to be done even when stopping: stopAudio calls
    // waveOutReset, which marks every queued header done.
    while ((header.dwFlags & WHDR_DONE) == 0) {
      std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
    {
      std::lock_guard<std::mutex> wave_lock(state.wave_mutex);
      if (state.wave_out != nullptr) {
        ::waveOutUnprepareHeader(state.wave_out, &header, sizeof(header));
      }
    }
  }
}

bool StartPlayback(int sample_rate, int channels) {
  NexaState& state = State();
  sample_rate = std::clamp(sample_rate, 8000, 192000);
  channels = std::clamp(channels, 1, 2);

  if (state.playing.load()) {
    if (state.playback_rate == sample_rate &&
        state.playback_channels == channels) {
      return true;  // already open with these settings
    }
    // Settings changed: restart below.
    state.playing.store(false);
    state.playback_cv.notify_all();
    {
      std::lock_guard<std::mutex> wave_lock(state.wave_mutex);
      if (state.wave_out != nullptr) ::waveOutReset(state.wave_out);
    }
    if (state.playback_thread.joinable()) state.playback_thread.join();
    std::lock_guard<std::mutex> wave_lock(state.wave_mutex);
    if (state.wave_out != nullptr) {
      ::waveOutClose(state.wave_out);
      state.wave_out = nullptr;
    }
  }

  WAVEFORMATEX format{};
  format.wFormatTag = WAVE_FORMAT_PCM;
  format.nChannels = static_cast<WORD>(channels);
  format.nSamplesPerSec = static_cast<DWORD>(sample_rate);
  format.wBitsPerSample = 16;
  format.nBlockAlign =
      static_cast<WORD>(channels * format.wBitsPerSample / 8);
  format.nAvgBytesPerSec = format.nSamplesPerSec * format.nBlockAlign;

  HWAVEOUT handle = nullptr;
  if (::waveOutOpen(&handle, WAVE_MAPPER, &format, 0, 0,
                    CALLBACK_NULL) != MMSYSERR_NOERROR ||
      handle == nullptr) {
    return false;
  }
  {
    std::lock_guard<std::mutex> wave_lock(state.wave_mutex);
    state.wave_out = handle;
  }
  state.playback_rate = sample_rate;
  state.playback_channels = channels;
  {
    std::lock_guard<std::mutex> lock(state.playback_mutex);
    state.playback_queue.clear();
  }
  state.playing.store(true);
  state.playback_thread = std::thread(&PlaybackThreadMain);
  return true;
}

void StopPlayback() {
  NexaState& state = State();
  if (!state.playing.load() && !state.playback_thread.joinable()) {
    std::lock_guard<std::mutex> wave_lock(state.wave_mutex);
    if (state.wave_out != nullptr) {
      ::waveOutClose(state.wave_out);
      state.wave_out = nullptr;
    }
    return;
  }
  state.playing.store(false);
  state.playback_cv.notify_all();
  {
    std::lock_guard<std::mutex> wave_lock(state.wave_mutex);
    if (state.wave_out != nullptr) ::waveOutReset(state.wave_out);
  }
  if (state.playback_thread.joinable()) state.playback_thread.join();
  {
    std::lock_guard<std::mutex> wave_lock(state.wave_mutex);
    if (state.wave_out != nullptr) {
      ::waveOutClose(state.wave_out);
      state.wave_out = nullptr;
    }
  }
  std::lock_guard<std::mutex> lock(state.playback_mutex);
  state.playback_queue.clear();
}

// ---------------------------------------------------------------------------
// Remote control injection (mouse / wheel / keys / text).
// ---------------------------------------------------------------------------

bool SendMouseInput(DWORD flags, DWORD mouse_data = 0) {
  INPUT input{};
  input.type = INPUT_MOUSE;
  input.mi.dwFlags = flags;
  input.mi.mouseData = mouse_data;
  return ::SendInput(1, &input, sizeof(INPUT)) == 1;
}

bool SendKeyInput(WORD virtual_key, bool down) {
  INPUT input{};
  input.type = INPUT_KEYBOARD;
  input.ki.wVk = virtual_key;
  input.ki.dwFlags = down ? 0 : KEYEVENTF_KEYUP;
  // Extended keys need the flag or e.g. right Ctrl / arrows misbehave.
  switch (virtual_key) {
    case VK_RCONTROL:
    case VK_RMENU:
    case VK_LEFT:
    case VK_RIGHT:
    case VK_UP:
    case VK_DOWN:
    case VK_HOME:
    case VK_END:
    case VK_PRIOR:
    case VK_NEXT:
    case VK_INSERT:
    case VK_DELETE:
    case VK_DIVIDE:
    case VK_NUMLOCK:
      input.ki.dwFlags |= KEYEVENTF_EXTENDEDKEY;
      break;
    default:
      break;
  }
  return ::SendInput(1, &input, sizeof(INPUT)) == 1;
}

// Maps a key name from Dart to a virtual-key code. Accepts common names
// ("enter", "esc", "arrowleft", "f5", ...), single characters ("a", "7",
// "-") via the current keyboard layout, and numeric codes handled by the
// caller. Returns 0 when unknown.
WORD VirtualKeyForName(const std::string& raw_name) {
  const std::string name = ToLowerAscii(raw_name);
  struct Entry {
    const char* name;
    WORD vk;
  };
  static const Entry kEntries[] = {
      {"enter", VK_RETURN},   {"return", VK_RETURN},
      {"esc", VK_ESCAPE},     {"escape", VK_ESCAPE},
      {"tab", VK_TAB},        {"backspace", VK_BACK},
      {"space", VK_SPACE},    {"delete", VK_DELETE},
      {"del", VK_DELETE},     {"insert", VK_INSERT},
      {"home", VK_HOME},      {"end", VK_END},
      {"pageup", VK_PRIOR},   {"pagedown", VK_NEXT},
      {"left", VK_LEFT},      {"arrowleft", VK_LEFT},
      {"right", VK_RIGHT},    {"arrowright", VK_RIGHT},
      {"up", VK_UP},          {"arrowup", VK_UP},
      {"down", VK_DOWN},      {"arrowdown", VK_DOWN},
      {"shift", VK_SHIFT},    {"lshift", VK_LSHIFT},
      {"rshift", VK_RSHIFT},  {"ctrl", VK_CONTROL},
      {"control", VK_CONTROL},{"lctrl", VK_LCONTROL},
      {"rctrl", VK_RCONTROL}, {"alt", VK_MENU},
      {"lalt", VK_LMENU},     {"ralt", VK_RMENU},
      {"win", VK_LWIN},       {"meta", VK_LWIN},
      {"super", VK_LWIN},     {"capslock", VK_CAPITAL},
      {"numlock", VK_NUMLOCK},{"scrolllock", VK_SCROLL},
      {"printscreen", VK_SNAPSHOT}, {"pause", VK_PAUSE},
      {"menu", VK_APPS},
      {"f1", VK_F1},   {"f2", VK_F2},   {"f3", VK_F3},
      {"f4", VK_F4},   {"f5", VK_F5},   {"f6", VK_F6},
      {"f7", VK_F7},   {"f8", VK_F8},   {"f9", VK_F9},
      {"f10", VK_F10}, {"f11", VK_F11}, {"f12", VK_F12},
  };
  for (const Entry& entry : kEntries) {
    if (name == entry.name) return entry.vk;
  }
  const std::wstring wide = Utf8ToWide(raw_name);
  if (wide.size() == 1) {
    const SHORT scan = ::VkKeyScanW(wide[0]);
    if (scan != -1) return static_cast<WORD>(scan & 0xFF);
  }
  return 0;
}

bool InjectControl(const EncodableMap* args) {
  if (args == nullptr) return false;
  std::string type;
  if (!GetStringArg(args, "type", &type)) return false;
  type = ToLowerAscii(type);

  // Optional pointer position, normalised 0..1 inside one display.
  int display_id = 0;
  GetIntArg(args, "displayId", &display_id);
  double norm_x = 0.0;
  double norm_y = 0.0;
  const bool has_x = GetDoubleArg(args, "x", &norm_x);
  const bool has_y = GetDoubleArg(args, "y", &norm_y);
  if ((type == "move" || type == "down" || type == "up" ||
       type == "scroll") &&
      (has_x || has_y)) {
    const std::vector<DisplayInfo> displays = EnumerateDisplays();
    const DisplayInfo* display = nullptr;
    for (const DisplayInfo& d : displays) {
      if (d.id == display_id) display = &d;
    }
    if (display == nullptr && !displays.empty()) display = &displays[0];
    if (display != nullptr) {
      POINT current{};
      ::GetCursorPos(&current);
      const double cx = has_x ? std::clamp(norm_x, 0.0, 1.0)
                              : (display->width > 1
                                     ? static_cast<double>(current.x -
                                                           display->x) /
                                           (display->width - 1)
                                     : 0.0);
      const double cy = has_y ? std::clamp(norm_y, 0.0, 1.0)
                              : (display->height > 1
                                     ? static_cast<double>(current.y -
                                                           display->y) /
                                           (display->height - 1)
                                     : 0.0);
      const int abs_x = display->x + static_cast<int>(std::llround(
                                         cx * (display->width - 1)));
      const int abs_y = display->y + static_cast<int>(std::llround(
                                         cy * (display->height - 1)));
      ::SetCursorPos(abs_x, abs_y);
    }
  }

  if (type == "move") {
    return has_x || has_y;
  }

  if (type == "down" || type == "up") {
    // button: 0 = left, 1 = right, 2 = middle; "left"/"right"/"middle"
    // strings are accepted too.
    int button = 0;
    std::string button_name;
    if (GetStringArg(args, "button", &button_name)) {
      button_name = ToLowerAscii(button_name);
      if (button_name == "right") button = 1;
      if (button_name == "middle") button = 2;
    } else {
      GetIntArg(args, "button", &button);
    }
    DWORD flags = 0;
    if (button == 1) {
      flags = type == "down" ? MOUSEEVENTF_RIGHTDOWN : MOUSEEVENTF_RIGHTUP;
    } else if (button == 2) {
      flags = type == "down" ? MOUSEEVENTF_MIDDLEDOWN : MOUSEEVENTF_MIDDLEUP;
    } else {
      flags = type == "down" ? MOUSEEVENTF_LEFTDOWN : MOUSEEVENTF_LEFTUP;
    }
    return SendMouseInput(flags);
  }

  if (type == "scroll") {
    // delta is in wheel notches: 1.0 = one notch up, -1.0 = one notch
    // down. Fractional values give smooth scrolling.
    double delta = 0.0;
    GetDoubleArg(args, "delta", &delta);
    double delta_x = 0.0;
    const bool has_delta_x = GetDoubleArg(args, "deltaX", &delta_x);
    bool ok = true;
    if (delta != 0.0) {
      const auto amount = static_cast<DWORD>(static_cast<int>(
          std::llround(delta * WHEEL_DELTA)));
      ok = SendMouseInput(MOUSEEVENTF_WHEEL, amount) && ok;
    }
    if (has_delta_x && delta_x != 0.0) {
      const auto amount = static_cast<DWORD>(static_cast<int>(
          std::llround(delta_x * WHEEL_DELTA)));
      ok = SendMouseInput(MOUSEEVENTF_HWHEEL, amount) && ok;
    }
    return ok;
  }

  if (type == "key") {
    WORD vk = 0;
    std::string key_name;
    int key_code = 0;
    if (GetStringArg(args, "key", &key_name)) {
      vk = VirtualKeyForName(key_name);
    } else if (GetIntArg(args, "key", &key_code)) {
      vk = static_cast<WORD>(key_code);
    }
    if (vk == 0) return false;

    // Optional modifiers: ["ctrl", "shift", ...] held during the press.
    std::vector<WORD> modifiers;
    if (const EncodableValue* mods = FindArg(args, "modifiers")) {
      if (const auto* list = std::get_if<EncodableList>(mods)) {
        for (const EncodableValue& item : *list) {
          if (const auto* s = std::get_if<std::string>(&item)) {
            const WORD mod_vk = VirtualKeyForName(*s);
            if (mod_vk != 0) modifiers.push_back(mod_vk);
          }
        }
      }
    }
    if (key_name.size() == 1) {
      const std::wstring wide_key = Utf8ToWide(key_name);
      if (wide_key.size() == 1) {
        const SHORT scan = ::VkKeyScanW(wide_key[0]);
        if (scan != -1 && (scan & 0x0100) != 0) {
          modifiers.insert(modifiers.begin(), VK_SHIFT);
        }
      }
    }
    bool ok = true;
    for (WORD mod : modifiers) ok = SendKeyInput(mod, true) && ok;
    ok = SendKeyInput(vk, true) && ok;
    ok = SendKeyInput(vk, false) && ok;
    for (auto it = modifiers.rbegin(); it != modifiers.rend(); ++it) {
      ok = SendKeyInput(*it, false) && ok;
    }
    return ok;
  }

  if (type == "text") {
    std::string text;
    if (!GetStringArg(args, "text", &text)) return false;
    const std::wstring wide = Utf8ToWide(text);
    bool ok = true;
    // KEYEVENTF_UNICODE types any character (Bengali included) without
    // depending on the active keyboard layout. Surrogate pairs are sent
    // as their two UTF-16 units in order, which Windows reassembles.
    wchar_t previous = L'\0';
    for (wchar_t ch : wide) {
      if (ch == L'\n' && previous == L'\r') {
        previous = ch;
        continue;  // CRLF is a single Enter
      }
      previous = ch;
      if (ch == L'\n' || ch == L'\r') {
        ok = SendKeyInput(VK_RETURN, true) && ok;
        ok = SendKeyInput(VK_RETURN, false) && ok;
        continue;
      }
      INPUT inputs[2]{};
      inputs[0].type = INPUT_KEYBOARD;
      inputs[0].ki.wScan = static_cast<WORD>(ch);
      inputs[0].ki.dwFlags = KEYEVENTF_UNICODE;
      inputs[1] = inputs[0];
      inputs[1].ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;
      ok = ::SendInput(2, inputs, sizeof(INPUT)) == 2 && ok;
    }
    return ok;
  }

  return false;
}

// ---------------------------------------------------------------------------
// Device name + integrity
// ---------------------------------------------------------------------------

std::string DeviceName() {
  wchar_t buffer[MAX_COMPUTERNAME_LENGTH + 1]{};
  DWORD size = static_cast<DWORD>(std::size(buffer));
  if (::GetComputerNameW(buffer, &size)) {
    return WideToUtf8(std::wstring(buffer, size));
  }
  return "Windows PC";
}

EncodableValue CheckIntegrity() {
  wchar_t path[MAX_PATH]{};
  const DWORD length = ::GetModuleFileNameW(
      nullptr, path, static_cast<DWORD>(std::size(path)));
  std::string reason;
  bool ok = false;
  if (length == 0 || length >= std::size(path)) {
    reason = "Executable path could not be read";
  } else {
    std::wstring wide_path(path, length);
    const size_t slash = wide_path.find_last_of(L"\\/");
    const std::wstring file_name = slash == std::wstring::npos
                                       ? wide_path
                                       : wide_path.substr(slash + 1);
    const std::string name = ToLowerAscii(WideToUtf8(file_name));
    // The shipped exe must still carry the app name (e.g.
    // "nexa_screen_share.exe" or "Nexa Screen Share.exe"). A renamed or
    // repackaged copy fails here; Dart decides what to do with that.
    // Tighten kExpectedNameParts in one place if the product name changes.
    const bool looks_right = name.find("nexa") != std::string::npos &&
                             name.find("screen") != std::string::npos &&
                             name.size() > 4 &&
                             name.substr(name.size() - 4) == ".exe";
    ok = looks_right;
    reason = looks_right
                 ? "ok"
                 : "Executable name does not match Nexa Screen Share: " +
                       WideToUtf8(file_name);
  }
  EncodableMap map;
  map[EncodableValue(std::string("ok"))] = EncodableValue(ok);
  map[EncodableValue(std::string("reason"))] = EncodableValue(reason);
  return EncodableValue(std::move(map));
}

// ---------------------------------------------------------------------------
// Capture start / stop (UI thread only)
// ---------------------------------------------------------------------------

void ApplyCaptureConfig(const EncodableMap* args) {
  NexaState& state = State();
  int quality = state.quality.load();
  int fps = state.fps.load();
  double scale = state.scale_milli.load() / 1000.0;
  GetIntArg(args, "quality", &quality);
  GetIntArg(args, "fps", &fps);
  GetDoubleArg(args, "scale", &scale);
  state.quality.store(std::clamp(quality, 10, 100));
  state.fps.store(std::clamp(fps, 1, 60));
  state.scale_milli.store(
      static_cast<int>(std::llround(std::clamp(scale, 0.1, 2.0) * 1000.0)));
  state.force_frame.store(true);  // re-send cached frame at new settings
}

void StopAudioCaptureLocked() {
  NexaState& state = State();
  state.audio_capturing.store(false);
  if (state.audio_thread.joinable()) state.audio_thread.join();
}

bool StartCapture(const EncodableMap* args) {
  NexaState& state = State();
  std::lock_guard<std::mutex> lock(state.capture_mutex);
  ApplyCaptureConfig(args);

  bool want_audio = false;
  GetBoolArg(args, "audio", &want_audio);

  if (EnumerateDisplays().empty()) return false;

  if (!state.capturing.load()) {
    if (state.capture_thread.joinable()) state.capture_thread.join();
    state.capturing.store(true);
    state.capture_thread = std::thread(&CaptureThreadMain);
  }
  if (want_audio && !state.audio_capturing.load()) {
    if (state.audio_thread.joinable()) state.audio_thread.join();
    state.audio_capturing.store(true);
    state.audio_thread = std::thread(&AudioCaptureThreadMain);
  } else if (!want_audio && state.audio_capturing.load()) {
    StopAudioCaptureLocked();
  }
  return true;
}

void StopCapture() {
  NexaState& state = State();
  std::lock_guard<std::mutex> lock(state.capture_mutex);
  state.capturing.store(false);
  StopAudioCaptureLocked();
  if (state.capture_thread.joinable()) state.capture_thread.join();
  // No captureStopped event for a manual stop: the caller already knows.
  // That event is reserved for capture dying on its own.
}

// ---------------------------------------------------------------------------
// Method channel dispatch
// ---------------------------------------------------------------------------

void HandleMethodCall(
    const flutter::MethodCall<EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  NexaState& state = State();
  const std::string& method = call.method_name();
  const EncodableMap* args = AsMap(call.arguments());

  if (method == "getDisplays") {
    result->Success(DisplaysToEncodable(EnumerateDisplays()));
  } else if (method == "startCapture") {
    result->Success(EncodableValue(StartCapture(args)));
  } else if (method == "stopCapture") {
    StopCapture();
    result->Success(EncodableValue(true));
  } else if (method == "setCaptureQuality") {
    std::lock_guard<std::mutex> lock(state.capture_mutex);
    ApplyCaptureConfig(args);
    result->Success(EncodableValue(true));
  } else if (method == "injectControl") {
    result->Success(EncodableValue(InjectControl(args)));
  } else if (method == "playAudio") {
    int sample_rate = kAudioSampleRate;
    int channels = kAudioChannels;
    GetIntArg(args, "sampleRate", &sample_rate);
    GetIntArg(args, "channels", &channels);
    result->Success(EncodableValue(StartPlayback(sample_rate, channels)));
  } else if (method == "feedAudio") {
    const EncodableValue* pcm = FindArg(args, "pcm");
    const auto* bytes =
        pcm != nullptr ? std::get_if<std::vector<uint8_t>>(pcm) : nullptr;
    if (bytes == nullptr || bytes->empty()) {
      result->Success(EncodableValue(false));
      return;
    }
    if (!state.playing.load()) {
      // Be forgiving: feeding without playAudio opens the default
      // 48 kHz stereo output instead of dropping the sound.
      if (!StartPlayback(kAudioSampleRate, kAudioChannels)) {
        result->Success(EncodableValue(false));
        return;
      }
    }
    {
      std::lock_guard<std::mutex> lock(state.playback_mutex);
      // Cap the queue at roughly two seconds so a fast sender cannot
      // build up ever-growing playback delay; oldest audio is dropped.
      const size_t max_bytes = static_cast<size_t>(state.playback_rate) *
                               state.playback_channels * 2 * 2;
      size_t queued = 0;
      for (const auto& item : state.playback_queue) queued += item.size();
      while (queued > max_bytes && !state.playback_queue.empty()) {
        queued -= state.playback_queue.front().size();
        state.playback_queue.pop_front();
      }
      // Split into <= 8 KB blocks so waveOut headers stay short-lived.
      constexpr size_t kBlock = 8192;
      for (size_t offset = 0; offset < bytes->size(); offset += kBlock) {
        const size_t count = std::min(kBlock, bytes->size() - offset);
        state.playback_queue.emplace_back(bytes->begin() + offset,
                                          bytes->begin() + offset + count);
      }
    }
    state.playback_cv.notify_all();
    result->Success(EncodableValue(true));
  } else if (method == "stopAudio") {
    StopPlayback();
    result->Success(EncodableValue(true));
  } else if (method == "getDeviceName") {
    result->Success(EncodableValue(DeviceName()));
  } else if (method == "checkIntegrity") {
    result->Success(CheckIntegrity());
  } else {
    result->NotImplemented();
  }
}

}  // namespace

void RegisterNexaScreenShare(flutter::BinaryMessenger* messenger, HWND hwnd) {
  if (messenger == nullptr) return;
  NexaState& state = State();
  state.hwnd = hwnd;
  if (state.method_channel) return;  // already registered

  // Hidden message-only window on this (platform) thread: capture and
  // audio threads post events here, and the window procedure forwards
  // them to the EventSink on the correct thread.
  WNDCLASSEXW window_class{};
  window_class.cbSize = sizeof(window_class);
  window_class.lpfnWndProc = &MessageWindowProc;
  window_class.hInstance = ::GetModuleHandleW(nullptr);
  window_class.lpszClassName = L"NexaScreenShareMessageWindow";
  ::RegisterClassExW(&window_class);  // ERROR_CLASS_ALREADY_EXISTS is fine
  state.message_window = ::CreateWindowExW(
      0, window_class.lpszClassName, L"", 0, 0, 0, 0, 0, HWND_MESSAGE,
      nullptr, window_class.hInstance, nullptr);

  state.method_channel =
      std::make_unique<flutter::MethodChannel<EncodableValue>>(
          messenger, kMethodChannelName,
          &flutter::StandardMethodCodec::GetInstance());
  state.method_channel->SetMethodCallHandler(
      [](const flutter::MethodCall<EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        HandleMethodCall(call, std::move(result));
      });

  state.event_channel =
      std::make_unique<flutter::EventChannel<EncodableValue>>(
          messenger, kEventChannelName,
          &flutter::StandardMethodCodec::GetInstance());
  state.event_channel->SetStreamHandler(
      std::make_unique<flutter::StreamHandlerFunctions<EncodableValue>>(
          // onListen
          [](const EncodableValue*,
             std::unique_ptr<flutter::EventSink<EncodableValue>>&& events)
              -> std::unique_ptr<flutter::StreamHandlerError<EncodableValue>> {
            NexaState& s = State();
            {
              std::lock_guard<std::mutex> lock(s.sink_mutex);
              s.event_sink = std::move(events);
            }
            s.has_listener.store(true);
            s.force_frame.store(true);  // new listener gets a frame fast
            return nullptr;
          },
          // onCancel
          [](const EncodableValue*)
              -> std::unique_ptr<flutter::StreamHandlerError<EncodableValue>> {
            NexaState& s = State();
            s.has_listener.store(false);
            std::lock_guard<std::mutex> lock(s.sink_mutex);
            s.event_sink.reset();
            return nullptr;
          }));
}
