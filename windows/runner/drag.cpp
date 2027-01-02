#include "drag.h"

#include <exdisp.h>
#include <ole2.h>
#include <shellapi.h>
#include <shlguid.h>
#include <shlobj.h>
#include <wrl/client.h>

#include <utility>
#include <vector>

using Microsoft::WRL::ComPtr;

namespace drag {
namespace {

bool HasFiles(IDataObject* data) {
  FORMATETC f = {CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  return data && data->QueryGetData(&f) == S_OK;
}

std::wstring PathsIn(IDataObject* data) {
  FORMATETC f = {CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  STGMEDIUM m = {};
  std::wstring all;
  if (FAILED(data->GetData(&f, &m))) return all;
  if (auto drop = static_cast<HDROP>(::GlobalLock(m.hGlobal))) {
    const UINT n = ::DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
    for (UINT i = 0; i < n; ++i) {
      std::wstring path(::DragQueryFileW(drop, i, nullptr, 0) + 1, L'\0');
      path.resize(::DragQueryFileW(drop, i, &path[0], static_cast<UINT>(path.size())));
      if (!all.empty()) all += L'\n';
      all += path;
    }
    ::GlobalUnlock(m.hGlobal);
  }
  ::ReleaseStgMedium(&m);
  return all;
}

class DropTarget : public IDropTarget {
 public:
  DropTarget(HWND window, std::function<void(const Event&)> on_event)
      : window_(window), on_event_(std::move(on_event)) {}

  void Accept(bool yes) { accept_ = yes; }
  void Forget() { on_event_ = nullptr; }

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** out) override {
    if (id == IID_IUnknown || id == IID_IDropTarget) {
      *out = static_cast<IDropTarget*>(this);
      AddRef();
      return S_OK;
    }
    *out = nullptr;
    return E_NOINTERFACE;
  }
  ULONG STDMETHODCALLTYPE AddRef() override { return ::InterlockedIncrement(&count_); }
  ULONG STDMETHODCALLTYPE Release() override {
    const LONG n = ::InterlockedDecrement(&count_);
    if (n == 0) delete this;
    return n;
  }

  HRESULT STDMETHODCALLTYPE DragEnter(IDataObject* data, DWORD keys, POINTL at,
                                      DWORD* effect) override {
    files_ = HasFiles(data);
    accept_ = false;
    last_ = {-1, -1};
    return DragOver(keys, at, effect);
  }

  HRESULT STDMETHODCALLTYPE DragOver(DWORD keys, POINTL at, DWORD* effect) override {
    const POINT p = Inside(at);
    if (files_ && (p.x != last_.x || p.y != last_.y)) {
      last_ = p;
      Tell({Event::Kind::kOver, p, (keys & MK_SHIFT) != 0, {}});
    }
    *effect = !files_ || !accept_ ? DROPEFFECT_NONE
              : (keys & MK_SHIFT) && (*effect & DROPEFFECT_MOVE) ? DROPEFFECT_MOVE
                                                                : *effect & DROPEFFECT_COPY
                                                                      ? DROPEFFECT_COPY
                                                                      : DROPEFFECT_NONE;
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE DragLeave() override {
    if (files_) Tell({Event::Kind::kLeave, {}, false, {}});
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE Drop(IDataObject* data, DWORD keys, POINTL at,
                                 DWORD* effect) override {
    if (files_) {
      Tell({Event::Kind::kDrop, Inside(at), (keys & MK_SHIFT) != 0, PathsIn(data)});
    }
    // The app copies or moves by itself. Any other answer could make the source program
    // delete the files before that is done.
    *effect = DROPEFFECT_NONE;
    return S_OK;
  }

 private:
  virtual ~DropTarget() = default;
  POINT Inside(POINTL at) const {
    POINT p = {at.x, at.y};
    ::ScreenToClient(window_, &p);
    return p;
  }
  void Tell(const Event& e) const {
    if (on_event_) on_event_(e);
  }

  LONG count_ = 1;
  HWND window_;
  std::function<void(const Event&)> on_event_;
  bool files_ = false, accept_ = false;
  POINT last_ = {-1, -1};
};

// Tells Windows when the button goes up, and when Esc cancels.
class DropSource : public IDropSource {
 public:
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** out) override {
    if (id == IID_IUnknown || id == IID_IDropSource) {
      *out = static_cast<IDropSource*>(this);
      AddRef();
      return S_OK;
    }
    *out = nullptr;
    return E_NOINTERFACE;
  }
  ULONG STDMETHODCALLTYPE AddRef() override { return ::InterlockedIncrement(&count_); }
  ULONG STDMETHODCALLTYPE Release() override {
    const LONG n = ::InterlockedDecrement(&count_);
    if (n == 0) delete this;
    return n;
  }
  HRESULT STDMETHODCALLTYPE QueryContinueDrag(BOOL escape, DWORD keys) override {
    if (escape) return DRAGDROP_S_CANCEL;
    return keys & MK_LBUTTON ? S_OK : DRAGDROP_S_DROP;
  }
  HRESULT STDMETHODCALLTYPE GiveFeedback(DWORD) override {
    return DRAGDROP_S_USEDEFAULTCURSORS;
  }

 private:
  virtual ~DropSource() = default;
  LONG count_ = 1;
};

// Explorer moves files on the same drive unless it is told that a copy is meant.
void PreferCopy(IDataObject* data) {
  HGLOBAL h = ::GlobalAlloc(GMEM_MOVEABLE, sizeof(DWORD));
  if (!h) return;
  if (auto* v = static_cast<DWORD*>(::GlobalLock(h))) {
    *v = DROPEFFECT_COPY;
    ::GlobalUnlock(h);
  }
  FORMATETC f = {static_cast<CLIPFORMAT>(::RegisterClipboardFormatW(CFSTR_PREFERREDDROPEFFECT)),
                 nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  STGMEDIUM m = {};
  m.tymed = TYMED_HGLOBAL;
  m.hGlobal = h;
  if (FAILED(data->SetData(&f, &m, TRUE))) ::GlobalFree(h);
}

std::wstring PathOf(IShellBrowser* browser) {
  ComPtr<IShellView> view;
  ComPtr<IFolderView> folder;
  ComPtr<IPersistFolder2> persist;
  PIDLIST_ABSOLUTE id = nullptr;
  if (FAILED(browser->QueryActiveShellView(&view)) || FAILED(view.As(&folder)) ||
      FAILED(folder->GetFolder(IID_PPV_ARGS(&persist))) ||
      FAILED(persist->GetCurFolder(&id))) {
    return {};
  }
  wchar_t path[MAX_PATH] = {};
  const bool ok = ::SHGetPathFromIDListW(id, path);
  ::CoTaskMemFree(id);
  return ok ? path : L"";
}

}  // namespace

void Target::Start(HWND window, std::function<void(const Event&)> on_event) {
  Stop();
  auto* target = new DropTarget(window, std::move(on_event));
  if (FAILED(::RegisterDragDrop(window, target))) {
    target->Release();
    return;
  }
  window_ = window;
  target_ = target;
}

void Target::Stop() {
  if (!target_) return;
  static_cast<DropTarget*>(target_)->Forget();
  ::RevokeDragDrop(window_);
  target_->Release();
  target_ = nullptr;
}

void Target::Accept(bool yes) {
  if (target_) static_cast<DropTarget*>(target_)->Accept(yes);
}

void Out(HWND window, const std::wstring& paths) {
  std::vector<PIDLIST_ABSOLUTE> ids;
  for (size_t from = 0; from < paths.size();) {
    size_t end = paths.find(L'\n', from);
    if (end == std::wstring::npos) end = paths.size();
    PIDLIST_ABSOLUTE id = nullptr;
    if (SUCCEEDED(::SHParseDisplayName(paths.substr(from, end - from).c_str(), nullptr, &id, 0,
                                       nullptr))) {
      ids.push_back(id);
    }
    from = end + 1;
  }
  ComPtr<IShellItemArray> items;
  ComPtr<IDataObject> data;
  if (!ids.empty() &&
      SUCCEEDED(::SHCreateShellItemArrayFromIDLists(
          static_cast<UINT>(ids.size()), const_cast<PCIDLIST_ABSOLUTE_ARRAY>(ids.data()),
          &items)) &&
      SUCCEEDED(items->BindToHandler(nullptr, BHID_DataObject, IID_PPV_ARGS(&data)))) {
    PreferCopy(data.Get());
    ComPtr<IDropSource> source;
    source.Attach(new DropSource());
    DWORD effect = 0;
    ::SHDoDragDrop(window, data.Get(), source.Get(), DROPEFFECT_COPY | DROPEFFECT_MOVE, &effect);
  }
  for (auto id : ids) ::CoTaskMemFree(id);
}

std::wstring FolderUnderMouse() {
  POINT p;
  ::GetCursorPos(&p);
  HWND top = ::GetAncestor(::WindowFromPoint(p), GA_ROOT);
  if (!top) return {};
  wchar_t name[64] = {};
  ::GetClassNameW(top, name, 64);
  if (!::wcscmp(name, L"Progman") || !::wcscmp(name, L"WorkerW")) {
    PWSTR desktop = nullptr;
    std::wstring out;
    if (SUCCEEDED(::SHGetKnownFolderPath(FOLDERID_Desktop, 0, nullptr, &desktop))) out = desktop;
    ::CoTaskMemFree(desktop);
    return out;
  }
  // The tab that is open is the first one.
  HWND tab = ::FindWindowExW(top, nullptr, L"ShellTabWindowClass", nullptr);
  ComPtr<IShellWindows> windows;
  if (FAILED(::CoCreateInstance(CLSID_ShellWindows, nullptr, CLSCTX_ALL, IID_PPV_ARGS(&windows)))) {
    return {};
  }
  long n = 0;
  windows->get_Count(&n);
  for (long i = 0; i < n; ++i) {
    VARIANT index;
    ::VariantInit(&index);
    index.vt = VT_I4;
    index.lVal = i;
    ComPtr<IDispatch> one;
    ComPtr<IServiceProvider> services;
    ComPtr<IShellBrowser> browser;
    HWND own = nullptr;
    if (windows->Item(index, &one) != S_OK || !one || FAILED(one.As(&services)) ||
        FAILED(services->QueryService(SID_STopLevelBrowser, IID_PPV_ARGS(&browser))) ||
        FAILED(browser->GetWindow(&own))) {
      continue;
    }
    if (own == top || own == tab) return PathOf(browser.Get());
  }
  return {};
}

}  // namespace drag
