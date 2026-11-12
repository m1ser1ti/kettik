// Тест графики, звука и ввода для Wine-бутылки.
// Проверяет: создание устройства D3D11, компиляцию шейдеров, отрисовку с чтением пикселя,
// скорость кадров, вывод звука (waveOut), XInput, доставку клавиши, наличие D3D12.
// Запуск: gfx_test.exe [секунд_рендера]. Код выхода = число проваленных обязательных проверок.
#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <mmsystem.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <dxgi.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define W 640
#define H 480

static int g_keydown = 0;
static int g_fails = 0;

static void pass(const char *what) { printf("PASS  %s\n", what); }
static void fail(const char *what, long code) { printf("FAIL  %s (0x%08lx)\n", what, (unsigned long)code); g_fails++; }

static LRESULT CALLBACK WndProc(HWND h, UINT m, WPARAM w, LPARAM l) {
    if (m == WM_KEYDOWN && w == 'A') g_keydown = 1;
    if (m == WM_DESTROY) { PostQuitMessage(0); return 0; }
    return DefWindowProcA(h, m, w, l);
}

static void pump(void) {
    MSG msg;
    while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE)) { TranslateMessage(&msg); DispatchMessageA(&msg); }
}

static const char *SHADER =
    // Синус и косинус угла считаются на процессоре: компилятор HLSL в старых Wine не знает sin/cos.
    "cbuffer C : register(b0) { float s; float k; float2 pad; };\n"
    "struct VSOut { float4 pos : SV_Position; float4 col : COLOR; };\n"
    "VSOut vs(float2 p : POSITION, float4 c : COLOR) {\n"
    "  VSOut o;\n"
    "  o.pos = float4(p.x * k - p.y * s, p.x * s + p.y * k, 0.5, 1.0); o.col = c; return o; }\n"
    "float4 ps(VSOut i) : SV_Target { return i.col; }\n";

typedef struct { float x, y, r, g, b, a; } Vertex;

static void test_d3d11(HWND hwnd, int seconds) {
    DXGI_SWAP_CHAIN_DESC sd;
    memset(&sd, 0, sizeof sd);
    sd.BufferCount = 1;
    sd.BufferDesc.Width = W;
    sd.BufferDesc.Height = H;
    sd.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    sd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    sd.OutputWindow = hwnd;
    sd.SampleDesc.Count = 1;
    sd.Windowed = TRUE;

    D3D_FEATURE_LEVEL want[] = { D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_10_0 };
    D3D_FEATURE_LEVEL got = 0;
    IDXGISwapChain *sc = NULL;
    ID3D11Device *dev = NULL;
    ID3D11DeviceContext *ctx = NULL;
    HRESULT hr = D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, want, 2,
                                               D3D11_SDK_VERSION, &sd, &sc, &dev, &got, &ctx);
    if (FAILED(hr)) { fail("D3D11: создание устройства", hr); return; }
    printf("PASS  D3D11: устройство создано, feature level %x.%x\n", (got >> 12) & 0xf, (got >> 8) & 0xf);

    IDXGIDevice *dxgi = NULL;
    if (SUCCEEDED(ID3D11Device_QueryInterface(dev, &IID_IDXGIDevice, (void **)&dxgi))) {
        IDXGIAdapter *ad = NULL;
        DXGI_ADAPTER_DESC d;
        if (SUCCEEDED(IDXGIDevice_GetAdapter(dxgi, &ad)) && SUCCEEDED(IDXGIAdapter_GetDesc(ad, &d))) {
            printf("INFO  Видеоадаптер: %ls, VRAM %lu МБ\n", d.Description,
                   (unsigned long)(d.DedicatedVideoMemory >> 20));
            IDXGIAdapter_Release(ad);
        }
        IDXGIDevice_Release(dxgi);
    }

    ID3D11Texture2D *bb = NULL;
    ID3D11RenderTargetView *rtv = NULL;
    hr = IDXGISwapChain_GetBuffer(sc, 0, &IID_ID3D11Texture2D, (void **)&bb);
    if (SUCCEEDED(hr)) hr = ID3D11Device_CreateRenderTargetView(dev, (ID3D11Resource *)bb, NULL, &rtv);
    if (FAILED(hr)) { fail("D3D11: render target", hr); return; }

    ID3DBlob *vsb = NULL, *psb = NULL, *err = NULL;
    hr = D3DCompile(SHADER, strlen(SHADER), "test", NULL, NULL, "vs", "vs_4_0", 0, 0, &vsb, &err);
    if (SUCCEEDED(hr)) hr = D3DCompile(SHADER, strlen(SHADER), "test", NULL, NULL, "ps", "ps_4_0", 0, 0, &psb, &err);
    if (FAILED(hr)) {
        fail("D3D11: компиляция HLSL-шейдеров", hr);
        if (err) printf("      %s\n", (const char *)ID3D10Blob_GetBufferPointer(err));
        return;
    }
    pass("D3D11: HLSL-шейдеры скомпилированы (d3dcompiler)");

    ID3D11VertexShader *vs = NULL;
    ID3D11PixelShader *ps = NULL;
    ID3D11InputLayout *il = NULL;
    D3D11_INPUT_ELEMENT_DESC ied[] = {
        { "POSITION", 0, DXGI_FORMAT_R32G32_FLOAT, 0, 0, D3D11_INPUT_PER_VERTEX_DATA, 0 },
        { "COLOR", 0, DXGI_FORMAT_R32G32B32A32_FLOAT, 0, 8, D3D11_INPUT_PER_VERTEX_DATA, 0 },
    };
    hr = ID3D11Device_CreateVertexShader(dev, ID3D10Blob_GetBufferPointer(vsb), ID3D10Blob_GetBufferSize(vsb), NULL, &vs);
    if (SUCCEEDED(hr)) hr = ID3D11Device_CreatePixelShader(dev, ID3D10Blob_GetBufferPointer(psb), ID3D10Blob_GetBufferSize(psb), NULL, &ps);
    if (SUCCEEDED(hr)) hr = ID3D11Device_CreateInputLayout(dev, ied, 2, ID3D10Blob_GetBufferPointer(vsb), ID3D10Blob_GetBufferSize(vsb), &il);
    if (FAILED(hr)) { fail("D3D11: создание шейдеров", hr); return; }

    // Оранжевый треугольник, центр экрана лежит внутри него при любом угле поворота.
    Vertex verts[3] = {
        { 0.0f, 0.8f, 1.0f, 0.5f, 0.0f, 1.0f },
        { 0.8f, -0.8f, 1.0f, 0.5f, 0.0f, 1.0f },
        { -0.8f, -0.8f, 1.0f, 0.5f, 0.0f, 1.0f },
    };
    D3D11_BUFFER_DESC bd;
    memset(&bd, 0, sizeof bd);
    bd.ByteWidth = sizeof verts;
    bd.BindFlags = D3D11_BIND_VERTEX_BUFFER;
    D3D11_SUBRESOURCE_DATA init = { verts, 0, 0 };
    ID3D11Buffer *vb = NULL, *cb = NULL;
    hr = ID3D11Device_CreateBuffer(dev, &bd, &init, &vb);
    float cdata[4] = { 0, 1, 0, 0 };  // sin, cos, запас
    bd.ByteWidth = sizeof cdata;
    bd.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    init.pSysMem = cdata;
    if (SUCCEEDED(hr)) hr = ID3D11Device_CreateBuffer(dev, &bd, &init, &cb);

    D3D11_RASTERIZER_DESC rd;
    memset(&rd, 0, sizeof rd);
    rd.FillMode = D3D11_FILL_SOLID;
    rd.CullMode = D3D11_CULL_NONE;
    rd.DepthClipEnable = TRUE;
    ID3D11RasterizerState *rs = NULL;
    if (SUCCEEDED(hr)) hr = ID3D11Device_CreateRasterizerState(dev, &rd, &rs);

    D3D11_TEXTURE2D_DESC td;
    ID3D11Texture2D_GetDesc(bb, &td);
    td.Usage = D3D11_USAGE_STAGING;
    td.BindFlags = 0;
    td.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    td.MiscFlags = 0;
    ID3D11Texture2D *staging = NULL;
    if (SUCCEEDED(hr)) hr = ID3D11Device_CreateTexture2D(dev, &td, NULL, &staging);
    if (FAILED(hr)) { fail("D3D11: создание буферов", hr); return; }

    D3D11_VIEWPORT vp = { 0, 0, W, H, 0, 1 };
    UINT stride = sizeof(Vertex), offset = 0;
    const float clear[4] = { 0.0f, 0.0f, 0.2f, 1.0f };

    LARGE_INTEGER freq, t0, t;
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&t0);
    long frames = 0;
    double elapsed = 0;
    int pixel_checked = 0;
    while (elapsed < seconds) {
        pump();
        cdata[0] = (float)sin(elapsed);
        cdata[1] = (float)cos(elapsed);
        ID3D11DeviceContext_UpdateSubresource(ctx, (ID3D11Resource *)cb, 0, NULL, cdata, 0, 0);
        ID3D11DeviceContext_OMSetRenderTargets(ctx, 1, &rtv, NULL);
        ID3D11DeviceContext_RSSetViewports(ctx, 1, &vp);
        ID3D11DeviceContext_RSSetState(ctx, rs);
        ID3D11DeviceContext_ClearRenderTargetView(ctx, rtv, clear);
        ID3D11DeviceContext_IASetInputLayout(ctx, il);
        ID3D11DeviceContext_IASetPrimitiveTopology(ctx, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
        ID3D11DeviceContext_IASetVertexBuffers(ctx, 0, 1, &vb, &stride, &offset);
        ID3D11DeviceContext_VSSetShader(ctx, vs, NULL, 0);
        ID3D11DeviceContext_VSSetConstantBuffers(ctx, 0, 1, &cb);
        ID3D11DeviceContext_PSSetShader(ctx, ps, NULL, 0);
        ID3D11DeviceContext_Draw(ctx, 3, 0);

        if (!pixel_checked) {
            pixel_checked = 1;
            ID3D11DeviceContext_CopyResource(ctx, (ID3D11Resource *)staging, (ID3D11Resource *)bb);
            D3D11_MAPPED_SUBRESOURCE map;
            hr = ID3D11DeviceContext_Map(ctx, (ID3D11Resource *)staging, 0, D3D11_MAP_READ, 0, &map);
            if (FAILED(hr)) {
                fail("D3D11: чтение кадра", hr);
            } else {
                const unsigned char *c = (const unsigned char *)map.pData + (H / 2) * map.RowPitch + (W / 2) * 4;
                const unsigned char *k = (const unsigned char *)map.pData + 2 * map.RowPitch + 2 * 4;
                int center_ok = c[0] > 240 && c[1] > 110 && c[1] < 145 && c[2] < 15;
                int corner_ok = k[0] < 15 && k[1] < 15 && k[2] > 40 && k[2] < 62;
                printf("INFO  Пиксель в центре RGB(%d,%d,%d), в углу RGB(%d,%d,%d)\n", c[0], c[1], c[2], k[0], k[1], k[2]);
                if (center_ok && corner_ok) pass("D3D11: кадр отрисован верно (треугольник и фон)");
                else fail("D3D11: цвета кадра не совпали с ожидаемыми", 0);
                ID3D11DeviceContext_Unmap(ctx, (ID3D11Resource *)staging, 0);
            }
        }

        hr = IDXGISwapChain_Present(sc, 0, 0);
        if (FAILED(hr)) { fail("D3D11: Present", hr); break; }
        frames++;
        QueryPerformanceCounter(&t);
        elapsed = (double)(t.QuadPart - t0.QuadPart) / (double)freq.QuadPart;
    }
    if (frames > 0 && elapsed > 0) {
        printf("PASS  D3D11: показано %ld кадров за %.1f с, %.0f FPS (без вертикальной синхронизации)\n",
               frames, elapsed, frames / elapsed);
    }
}

static void test_d3d12(void) {
    static const GUID IID_Dev12 = { 0x189819f1, 0x1db6, 0x4b57, { 0xbe, 0x54, 0x18, 0x21, 0x33, 0x9b, 0x85, 0xf7 } };
    typedef HRESULT(WINAPI * CreateFn)(IUnknown *, D3D_FEATURE_LEVEL, REFIID, void **);
    HMODULE m = LoadLibraryA("d3d12.dll");
    if (!m) { printf("INFO  D3D12: d3d12.dll не загружается\n"); return; }
    CreateFn fn = (CreateFn)(void *)GetProcAddress(m, "D3D12CreateDevice");
    IUnknown *dev = NULL;
    HRESULT hr = fn ? fn(NULL, D3D_FEATURE_LEVEL_11_0, &IID_Dev12, (void **)&dev) : E_NOINTERFACE;
    if (SUCCEEDED(hr) && dev) { printf("INFO  D3D12: устройство создано\n"); IUnknown_Release(dev); }
    else printf("INFO  D3D12: устройство не создано (0x%08lx)\n", (unsigned long)hr);
}

static void test_audio(void) {
    printf("INFO  Звуковых устройств вывода: %u\n", waveOutGetNumDevs());
    WAVEFORMATEX wf = { WAVE_FORMAT_PCM, 1, 44100, 88200, 2, 16, 0 };
    HWAVEOUT wo = NULL;
    MMRESULT mr = waveOutOpen(&wo, WAVE_MAPPER, &wf, 0, 0, CALLBACK_NULL);
    if (mr != MMSYSERR_NOERROR) { fail("Звук: открытие устройства", mr); return; }
    static short buf[44100 / 4];  // 0,25 с тихого тона 440 Гц
    int n = sizeof buf / sizeof buf[0];
    for (int i = 0; i < n; i++) buf[i] = (short)(2500.0 * sin(2.0 * 3.14159265 * 440.0 * i / 44100.0));
    WAVEHDR hdr;
    memset(&hdr, 0, sizeof hdr);
    hdr.lpData = (LPSTR)buf;
    hdr.dwBufferLength = sizeof buf;
    waveOutPrepareHeader(wo, &hdr, sizeof hdr);
    mr = waveOutWrite(wo, &hdr, sizeof hdr);
    int waited = 0;
    while (mr == MMSYSERR_NOERROR && !(hdr.dwFlags & WHDR_DONE) && waited < 3000) { Sleep(20); waited += 20; }
    if (mr == MMSYSERR_NOERROR && (hdr.dwFlags & WHDR_DONE)) printf("PASS  Звук: буфер 0,25 с проигран за %d мс\n", waited);
    else fail("Звук: буфер не проигран", mr);
    waveOutUnprepareHeader(wo, &hdr, sizeof hdr);
    waveOutClose(wo);
}

static void test_input(HWND hwnd) {
    typedef DWORD(WINAPI * XGetState)(DWORD, void *);
    HMODULE m = LoadLibraryA("xinput1_4.dll");
    XGetState fn = m ? (XGetState)(void *)GetProcAddress(m, "XInputGetState") : NULL;
    if (!fn) {
        fail("XInput: xinput1_4.dll недоступна", GetLastError());
    } else {
        unsigned char state[32];
        DWORD r = fn(0, state);
        if (r == ERROR_SUCCESS) pass("XInput: геймпад 0 подключён");
        else if (r == ERROR_DEVICE_NOT_CONNECTED) pass("XInput: API работает, геймпад не подключён");
        else fail("XInput: неожиданный ответ", r);
    }

    SetForegroundWindow(hwnd);
    SetFocus(hwnd);
    pump();
    INPUT in[2];
    memset(in, 0, sizeof in);
    in[0].type = INPUT_KEYBOARD; in[0].ki.wVk = 'A';
    in[1].type = INPUT_KEYBOARD; in[1].ki.wVk = 'A'; in[1].ki.dwFlags = KEYEVENTF_KEYUP;
    SendInput(2, in, sizeof(INPUT));
    for (int i = 0; i < 25 && !g_keydown; i++) { Sleep(20); pump(); }
    printf("INFO  Клавиатура: синтетическое нажатие %s (реальную клавиатуру Mac это не проверяет)\n",
           g_keydown ? "дошло до окна" : "до окна не дошло");
}

int main(int argc, char **argv) {
    int seconds = argc > 1 ? atoi(argv[1]) : 2;
    setvbuf(stdout, NULL, _IONBF, 0);

    HINSTANCE inst = GetModuleHandleA(NULL);
    WNDCLASSA wc;
    memset(&wc, 0, sizeof wc);
    wc.lpfnWndProc = WndProc;
    wc.hInstance = inst;
    wc.lpszClassName = "gfx_test";
    wc.hCursor = LoadCursor(NULL, IDC_ARROW);
    RegisterClassA(&wc);
    RECT r = { 0, 0, W, H };
    AdjustWindowRect(&r, WS_OVERLAPPEDWINDOW, FALSE);
    HWND hwnd = CreateWindowA("gfx_test", "gfx_test", WS_OVERLAPPEDWINDOW | WS_VISIBLE, 120, 120,
                              r.right - r.left, r.bottom - r.top, NULL, NULL, inst, NULL);
    if (!hwnd) { fail("Окно не создано", GetLastError()); return g_fails; }
    pump();

    test_d3d11(hwnd, seconds);
    test_d3d12();
    test_audio();
    test_input(hwnd);

    DestroyWindow(hwnd);
    printf("RESULT %s (провалено обязательных проверок: %d)\n", g_fails ? "FAIL" : "PASS", g_fails);
    return g_fails;
}
