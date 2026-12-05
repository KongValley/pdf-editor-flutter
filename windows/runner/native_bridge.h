#ifndef RUNNER_NATIVE_BRIDGE_H_
#define RUNNER_NATIVE_BRIDGE_H_

#include <windows.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <atomic>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

constexpr UINT kWmNativeAsyncComplete = WM_APP + 102;
constexpr UINT kWmFlushExternalFiles = WM_APP + 103;
constexpr ULONG_PTR kCopyDataOpenFilesMagic = 0x5044464FUL;
constexpr const wchar_t* kSingleInstanceMutexName =
    L"Local\\PdfEditorFlutter_SingleInstance_v1";
constexpr const wchar_t* kInstanceWindowPropName =
    L"PdfEditorFlutter_WindowMarker_v1";

struct NativeDispatchGuard {
  std::mutex mutex;
  bool alive = true;
  flutter::MethodChannel<flutter::EncodableValue>* channel = nullptr;
  std::vector<std::string> pending_external_files;
  std::atomic<bool> modal_open{false};
  std::atomic<bool> force_close{false};
  std::atomic<bool> close_prompt_active{false};
};

struct NativeAsyncPayload {
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result;
  bool ok = false;
  std::string error_code;
  std::string error_message;
  flutter::EncodableMap response;
};

void RegisterNativeBridge(
    flutter::BinaryMessenger* messenger,
    HWND hwnd,
    std::shared_ptr<NativeDispatchGuard> dispatch_guard,
    std::shared_ptr<std::atomic<bool>> document_dirty);

bool TryRequestFlutterClose(
    HWND hwnd,
    const std::shared_ptr<NativeDispatchGuard>& dispatch_guard,
    const std::shared_ptr<std::atomic<bool>>& document_dirty);

bool ShowUnsavedCloseFallbackDialog(
    HWND hwnd,
    const std::shared_ptr<NativeDispatchGuard>& dispatch_guard);

bool TryForwardArgsToExistingInstance(const std::vector<std::string>& args);

bool HandleIncomingCopyData(
    HWND hwnd,
    LPARAM lparam,
    const std::shared_ptr<NativeDispatchGuard>& dispatch_guard);

void FlushPendingExternalFiles(
    const std::shared_ptr<NativeDispatchGuard>& dispatch_guard);

#endif  // RUNNER_NATIVE_BRIDGE_H_
