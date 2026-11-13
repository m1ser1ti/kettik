// Нагрузочный бенчмарк Direct3D 11 для Wine-бутылки.
//
// Имитирует три вида нагрузки настоящей игры, каждая со своей ручкой:
//   --objects N   отдельные вызовы отрисовки с обновлением констант (нагрузка на процессор и слой D3D);
//   --fill K      полноэкранные полупрозрачные слои (нагрузка на видеоядро, растёт с разрешением);
//   --sync R      раунды «разбудить рабочие потоки и дождаться» за кадр (нагрузка на синхронизацию Wine,
//                 то, что ускоряют ESync и MSync).
// Прочее: --threads T, --seconds S, --warmup S, --width W, --height H, --fullscreen, --vsync, --plain.
//
// Печатает строки «BENCH имя=значение» и итог «RESULT PASS|FAIL». Код выхода 0 при успехе.
#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <dxgi.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAX_FRAMES 600000
#define MAX_THREADS 16
#define WINDOW_SECONDS 5

static int opt_objects = 3000, opt_fill = 6, opt_sync = 40, opt_threads = 4;
static int opt_seconds = 20, opt_warmup = 3, opt_width = 1280, opt_height = 720;
static int opt_fullscreen = 0, opt_vsync = 0, opt_plain = 0;

static LRESULT CALLBACK WndProc(HWND h, UINT m, WPARAM w, LPARAM l) {
    if (m == WM_DESTROY) { PostQuitMessage(0); return 0; }
    return DefWindowProcA(h, m, w, l);
}

static void pump(void) {
    MSG msg;
    while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE)) { TranslateMessage(&msg); DispatchMessageA(&msg); }
}

static int die(const char *what, long code) {
    printf("FAIL  %s (0x%08lx)\nRESULT FAIL\n", what, (unsigned long)code);
    return 1;
}

// Вершинный шейдер общий. Поворот задаётся готовыми sin и cos: старый компилятор HLSL в Wine их не знает.
#define SHADER_HEAD \
    "cbuffer C : register(b0) { float4 xform; float4 color; };\n" \
    "struct VSOut { float4 pos : SV_Position; float4 col : COLOR; float4 uv : TEXCOORD0; };\n" \
    "VSOut vs(float2 p : POSITION) {\n" \
    "  VSOut o;\n" \
    "  o.pos = float4(p.x * xform.z - p.y * xform.w + xform.x, p.x * xform.w + p.y * xform.z + xform.y, 0.5, 1.0);\n" \
    "  o.col = color; o.uv = float4(p.x * 0.5 + 0.5, p.y * 0.5 + 0.5, 0.0, 0.0); return o; }\n"

// Вариант с текстурой: три выборки с разным масштабом, как у материала с несколькими картами.
static const char *SHADER_TEX = SHADER_HEAD
    "Texture2D tex : register(t0);\n"
    "SamplerState smp : register(s0);\n"
    "float4 ps(VSOut i) : SV_Target {\n"
    "  float4 a = tex.Sample(smp, i.uv.xy * 4.0);\n"
    "  float4 b = tex.Sample(smp, i.uv.xy * 9.0 + 0.3);\n"
    "  float4 c = tex.Sample(smp, i.uv.xy * 17.0 + 0.7);\n"
    "  float4 m = a * 0.5 + b * 0.3 + c * 0.2;\n"
    "  float4 r = i.col * m + i.col * i.col * (1.0 - m) * 0.25;\n"
    "  r.w = i.col.w; return r; }\n";

// Запасной вариант без текстур: только арифметика, работает на любом компиляторе.
static const char *SHADER_PLAIN = SHADER_HEAD
    "float4 ps(VSOut i) : SV_Target {\n"
    "  float d = (i.uv.x - 0.5) * (i.uv.x - 0.5) + (i.uv.y - 0.5) * (i.uv.y - 0.5);\n"
    "  float4 r = i.col * (1.0 - d) + i.col * i.col * d;\n"
    "  r = r * 0.9 + float4(i.uv.x, i.uv.y, 0.5, 1.0) * 0.1;\n"
    "  r = r * (1.0 - d * 0.5) + r * r * d * 0.5;\n"
    "  r.w = i.col.w; return r; }\n";

// ---------- рабочие потоки ----------

static HANDLE start_event[MAX_THREADS], done_event[MAX_THREADS];
static CRITICAL_SECTION shared_lock;
static volatile LONG shared_counter;
static volatile LONG workers_quit;

static DWORD WINAPI worker(void *arg) {
    int index = (int)(INT_PTR)arg;
    for (;;) {
        WaitForSingleObject(start_event[index], INFINITE);
        if (workers_quit) return 0;
        EnterCriticalSection(&shared_lock);
        shared_counter++;
        LeaveCriticalSection(&shared_lock);
        SetEvent(done_event[index]);
    }
}

static void sync_rounds(int rounds) {
    for (int r = 0; r < rounds; r++) {
        for (int i = 0; i < opt_threads; i++) SetEvent(start_event[i]);
        WaitForMultipleObjects(opt_threads, done_event, TRUE, INFINITE);
    }
}

// ---------- статистика ----------

static double frame_ms[MAX_FRAMES];
// Время от начала кадра до вызова Present: работа самой программы и слоя Direct3D на процессоре.
// Остаток кадра — ожидание вывода (видеоядро и ограничение частоты экрана).
static double work_ms[MAX_FRAMES];
static double sorted_ms[MAX_FRAMES];

static int compare_double(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return x < y ? -1 : x > y;
}

static double percentile(int count, double p) {
    int index = (int)(p * (count - 1) + 0.5);
    return sorted_ms[index < 0 ? 0 : index >= count ? count - 1 : index];
}

// Средний FPS по самой медленной доле кадров (например, 0.01 — «1 % худших»).
static double low_fps(int count, double share) {
    int n = (int)(count * share);
    double sum = 0;
    if (n < 1) n = 1;
    for (int i = count - n; i < count; i++) sum += sorted_ms[i];
    return 1000.0 * n / sum;
}

static int int_option(int argc, char **argv, int *i, const char *name, int *value) {
    if (strcmp(argv[*i], name) != 0) return 0;
    if (*i + 1 < argc) *value = atoi(argv[++*i]);
    return 1;
}

int main(int argc, char **argv) {
    LARGE_INTEGER freq, launch, now, previous, measure_start;
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&launch);
    setvbuf(stdout, NULL, _IONBF, 0);

    for (int i = 1; i < argc; i++) {
        if (int_option(argc, argv, &i, "--objects", &opt_objects)) continue;
        if (int_option(argc, argv, &i, "--fill", &opt_fill)) continue;
        if (int_option(argc, argv, &i, "--sync", &opt_sync)) continue;
        if (int_option(argc, argv, &i, "--threads", &opt_threads)) continue;
        if (int_option(argc, argv, &i, "--seconds", &opt_seconds)) continue;
        if (int_option(argc, argv, &i, "--warmup", &opt_warmup)) continue;
        if (int_option(argc, argv, &i, "--width", &opt_width)) continue;
        if (int_option(argc, argv, &i, "--height", &opt_height)) continue;
        if (!strcmp(argv[i], "--fullscreen")) { opt_fullscreen = 1; continue; }
        if (!strcmp(argv[i], "--vsync")) { opt_vsync = 1; continue; }
        if (!strcmp(argv[i], "--plain")) { opt_plain = 1; continue; }
        printf("FAIL  неизвестный параметр %s\nRESULT FAIL\n", argv[i]);
        return 2;
    }
    if (opt_threads < 1) opt_threads = 1;
    if (opt_threads > MAX_THREADS) opt_threads = MAX_THREADS;
    if (opt_objects < 0) opt_objects = 0;
    if (opt_seconds < 1) opt_seconds = 1;

    HINSTANCE inst = GetModuleHandleA(NULL);
    WNDCLASSA wc;
    memset(&wc, 0, sizeof wc);
    wc.lpfnWndProc = WndProc;
    wc.hInstance = inst;
    wc.lpszClassName = "kettik_bench";
    wc.hCursor = LoadCursor(NULL, IDC_ARROW);
    RegisterClassA(&wc);

    HWND hwnd;
    if (opt_fullscreen) {
        opt_width = GetSystemMetrics(SM_CXSCREEN);
        opt_height = GetSystemMetrics(SM_CYSCREEN);
        hwnd = CreateWindowA("kettik_bench", "Kettik bench", WS_POPUP | WS_VISIBLE, 0, 0, opt_width, opt_height,
                             NULL, NULL, inst, NULL);
    } else {
        RECT r = { 0, 0, opt_width, opt_height };
        AdjustWindowRect(&r, WS_OVERLAPPEDWINDOW, FALSE);
        hwnd = CreateWindowA("kettik_bench", "Kettik bench", WS_OVERLAPPEDWINDOW | WS_VISIBLE, 40, 40,
                             r.right - r.left, r.bottom - r.top, NULL, NULL, inst, NULL);
    }
    if (!hwnd) return die("окно не создано", GetLastError());
    pump();

    DXGI_SWAP_CHAIN_DESC sd;
    memset(&sd, 0, sizeof sd);
    sd.BufferCount = 1;
    sd.BufferDesc.Width = opt_width;
    sd.BufferDesc.Height = opt_height;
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
    if (FAILED(hr)) return die("D3D11: создание устройства", hr);

    char adapter[160] = "неизвестен";
    IDXGIDevice *dxgi = NULL;
    if (SUCCEEDED(ID3D11Device_QueryInterface(dev, &IID_IDXGIDevice, (void **)&dxgi))) {
        IDXGIAdapter *ad = NULL;
        DXGI_ADAPTER_DESC d;
        if (SUCCEEDED(IDXGIDevice_GetAdapter(dxgi, &ad)) && SUCCEEDED(IDXGIAdapter_GetDesc(ad, &d))) {
            WideCharToMultiByte(CP_UTF8, 0, d.Description, -1, adapter, sizeof adapter, NULL, NULL);
            IDXGIAdapter_Release(ad);
        }
        IDXGIDevice_Release(dxgi);
    }

    ID3D11Texture2D *bb = NULL;
    ID3D11RenderTargetView *rtv = NULL;
    hr = IDXGISwapChain_GetBuffer(sc, 0, &IID_ID3D11Texture2D, (void **)&bb);
    if (SUCCEEDED(hr)) hr = ID3D11Device_CreateRenderTargetView(dev, (ID3D11Resource *)bb, NULL, &rtv);
    if (FAILED(hr)) return die("D3D11: render target", hr);

    // Шейдеры: сначала вариант с текстурой, при неудаче компиляции — запасной.
    const char *shader_name = "tex";
    const char *source = opt_plain ? SHADER_PLAIN : SHADER_TEX;
    ID3DBlob *vsb = NULL, *psb = NULL, *err = NULL;
    if (opt_plain) shader_name = "plain";
    hr = D3DCompile(source, strlen(source), "bench", NULL, NULL, "ps", "ps_4_0", 0, 0, &psb, &err);
    if (FAILED(hr) && !opt_plain) {
        shader_name = "plain";
        source = SHADER_PLAIN;
        err = NULL;
        hr = D3DCompile(source, strlen(source), "bench", NULL, NULL, "ps", "ps_4_0", 0, 0, &psb, &err);
    }
    if (SUCCEEDED(hr)) hr = D3DCompile(source, strlen(source), "bench", NULL, NULL, "vs", "vs_4_0", 0, 0, &vsb, &err);
    if (FAILED(hr)) {
        if (err) printf("      %s\n", (const char *)ID3D10Blob_GetBufferPointer(err));
        return die("D3D11: компиляция шейдеров", hr);
    }

    ID3D11VertexShader *vs = NULL;
    ID3D11PixelShader *ps = NULL;
    ID3D11InputLayout *il = NULL;
    D3D11_INPUT_ELEMENT_DESC ied[] = {
        { "POSITION", 0, DXGI_FORMAT_R32G32_FLOAT, 0, 0, D3D11_INPUT_PER_VERTEX_DATA, 0 },
    };
    hr = ID3D11Device_CreateVertexShader(dev, ID3D10Blob_GetBufferPointer(vsb), ID3D10Blob_GetBufferSize(vsb), NULL, &vs);
    if (SUCCEEDED(hr)) hr = ID3D11Device_CreatePixelShader(dev, ID3D10Blob_GetBufferPointer(psb), ID3D10Blob_GetBufferSize(psb), NULL, &ps);
    if (SUCCEEDED(hr)) hr = ID3D11Device_CreateInputLayout(dev, ied, 1, ID3D10Blob_GetBufferPointer(vsb), ID3D10Blob_GetBufferSize(vsb), &il);
    if (FAILED(hr)) return die("D3D11: создание шейдеров", hr);

    // Квадрат из двух треугольников.
    static const float quad[12] = { -1, -1, -1, 1, 1, 1, -1, -1, 1, 1, 1, -1 };
    D3D11_BUFFER_DESC bd;
    memset(&bd, 0, sizeof bd);
    bd.ByteWidth = sizeof quad;
    bd.BindFlags = D3D11_BIND_VERTEX_BUFFER;
    D3D11_SUBRESOURCE_DATA init = { quad, 0, 0 };
    ID3D11Buffer *vb = NULL, *cb = NULL;
    hr = ID3D11Device_CreateBuffer(dev, &bd, &init, &vb);

    // Один динамический буфер констант, перезаписываемый перед каждым вызовом отрисовки, как в играх.
    float constants[8];
    memset(&bd, 0, sizeof bd);
    bd.ByteWidth = sizeof constants;
    bd.Usage = D3D11_USAGE_DYNAMIC;
    bd.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    bd.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
    if (SUCCEEDED(hr)) hr = ID3D11Device_CreateBuffer(dev, &bd, NULL, &cb);

    D3D11_RASTERIZER_DESC rd;
    memset(&rd, 0, sizeof rd);
    rd.FillMode = D3D11_FILL_SOLID;
    rd.CullMode = D3D11_CULL_NONE;
    rd.DepthClipEnable = TRUE;
    ID3D11RasterizerState *rs = NULL;
    if (SUCCEEDED(hr)) hr = ID3D11Device_CreateRasterizerState(dev, &rd, &rs);

    D3D11_BLEND_DESC blend;
    memset(&blend, 0, sizeof blend);
    blend.RenderTarget[0].BlendEnable = TRUE;
    blend.RenderTarget[0].SrcBlend = D3D11_BLEND_SRC_ALPHA;
    blend.RenderTarget[0].DestBlend = D3D11_BLEND_INV_SRC_ALPHA;
    blend.RenderTarget[0].BlendOp = D3D11_BLEND_OP_ADD;
    blend.RenderTarget[0].SrcBlendAlpha = D3D11_BLEND_ONE;
    blend.RenderTarget[0].DestBlendAlpha = D3D11_BLEND_ZERO;
    blend.RenderTarget[0].BlendOpAlpha = D3D11_BLEND_OP_ADD;
    blend.RenderTarget[0].RenderTargetWriteMask = D3D11_COLOR_WRITE_ENABLE_ALL;
    ID3D11BlendState *alpha = NULL;
    if (SUCCEEDED(hr)) hr = ID3D11Device_CreateBlendState(dev, &blend, &alpha);
    if (FAILED(hr)) return die("D3D11: создание буферов и состояний", hr);

    ID3D11ShaderResourceView *srv = NULL;
    ID3D11SamplerState *sampler = NULL;
    if (!strcmp(shader_name, "tex")) {
        enum { TEX = 512 };
        unsigned char *pixels = malloc(TEX * TEX * 4);
        for (int y = 0; y < TEX; y++) {
            for (int x = 0; x < TEX; x++) {
                unsigned char *p = pixels + (y * TEX + x) * 4;
                p[0] = (unsigned char)(128 + 127 * sin(x * 0.07) * cos(y * 0.05));
                p[1] = (unsigned char)((x ^ y) & 0xff);
                p[2] = (unsigned char)(128 + 100 * sin((x + y) * 0.03));
                p[3] = 255;
            }
        }
        D3D11_TEXTURE2D_DESC td;
        memset(&td, 0, sizeof td);
        td.Width = TEX;
        td.Height = TEX;
        td.MipLevels = 1;
        td.ArraySize = 1;
        td.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
        td.SampleDesc.Count = 1;
        td.BindFlags = D3D11_BIND_SHADER_RESOURCE;
        D3D11_SUBRESOURCE_DATA tex_init = { pixels, TEX * 4, 0 };
        ID3D11Texture2D *texture = NULL;
        hr = ID3D11Device_CreateTexture2D(dev, &td, &tex_init, &texture);
        if (SUCCEEDED(hr)) hr = ID3D11Device_CreateShaderResourceView(dev, (ID3D11Resource *)texture, NULL, &srv);
        D3D11_SAMPLER_DESC smp;
        memset(&smp, 0, sizeof smp);
        smp.Filter = D3D11_FILTER_MIN_MAG_MIP_LINEAR;
        smp.AddressU = smp.AddressV = smp.AddressW = D3D11_TEXTURE_ADDRESS_WRAP;
        smp.MaxLOD = D3D11_FLOAT32_MAX;
        if (SUCCEEDED(hr)) hr = ID3D11Device_CreateSamplerState(dev, &smp, &sampler);
        free(pixels);
        if (FAILED(hr)) return die("D3D11: создание текстуры", hr);
    }

    InitializeCriticalSection(&shared_lock);
    HANDLE threads[MAX_THREADS];
    for (int i = 0; i < opt_threads; i++) {
        start_event[i] = CreateEventA(NULL, FALSE, FALSE, NULL);
        done_event[i] = CreateEventA(NULL, FALSE, FALSE, NULL);
        threads[i] = CreateThread(NULL, 0, worker, (void *)(INT_PTR)i, 0, NULL);
        if (!start_event[i] || !done_event[i] || !threads[i]) return die("рабочие потоки не созданы", GetLastError());
    }

    printf("INFO  Видеоадаптер: %s\n", adapter);
    printf("BENCH resolution=%dx%d\nBENCH fullscreen=%d\nBENCH vsync=%d\nBENCH shader=%s\n",
           opt_width, opt_height, opt_fullscreen, opt_vsync, shader_name);
    printf("BENCH objects=%d\nBENCH fill=%d\nBENCH sync=%d\nBENCH threads=%d\nBENCH warmup_s=%d\n",
           opt_objects, opt_fill, opt_sync, opt_threads, opt_warmup);

    D3D11_VIEWPORT vp = { 0, 0, (float)opt_width, (float)opt_height, 0, 1 };
    UINT stride = 2 * sizeof(float), offset = 0;
    const float clear[4] = { 0.02f, 0.03f, 0.08f, 1.0f };
    const float blend_factor[4] = { 0, 0, 0, 0 };
    int columns = (int)ceil(sqrt((double)(opt_objects > 0 ? opt_objects : 1) * opt_width / opt_height));
    int rows = opt_objects > 0 ? (opt_objects + columns - 1) / columns : 1;

    int frames = 0, measuring = 0, first_frame = 1;
    double startup_ms = 0, measured_s = 0, scene_time = 0;
    int window_frames[1024];
    int window_count = 0;
    memset(window_frames, 0, sizeof window_frames);
    QueryPerformanceCounter(&previous);
    measure_start = previous;
    LARGE_INTEGER scene_start = previous;

    for (;;) {
        pump();
        QueryPerformanceCounter(&now);
        scene_time = (double)(now.QuadPart - scene_start.QuadPart) / (double)freq.QuadPart;
        if (!measuring && scene_time >= opt_warmup) {
            measuring = 1;
            measure_start = now;
            previous = now;
        }
        if (measuring) {
            measured_s = (double)(now.QuadPart - measure_start.QuadPart) / (double)freq.QuadPart;
            if (measured_s >= opt_seconds || frames >= MAX_FRAMES) break;
        }

        sync_rounds(opt_sync);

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
        ID3D11DeviceContext_PSSetConstantBuffers(ctx, 0, 1, &cb);
        if (srv) {
            ID3D11DeviceContext_PSSetShaderResources(ctx, 0, 1, &srv);
            ID3D11DeviceContext_PSSetSamplers(ctx, 0, 1, &sampler);
        }

        ID3D11DeviceContext_OMSetBlendState(ctx, NULL, blend_factor, 0xffffffff);
        for (int i = 0; i < opt_objects; i++) {
            int cx = i % columns, cy = i / columns;
            float angle = (float)scene_time * (0.5f + (i % 7) * 0.2f) + i;
            float scale = 0.6f / columns;
            constants[0] = -1.0f + (cx + 0.5f) * 2.0f / columns + 0.3f / columns * (float)sin(scene_time + i);
            constants[1] = -1.0f + (cy + 0.5f) * 2.0f / rows;
            constants[2] = scale * (float)cos(angle);
            constants[3] = scale * (float)sin(angle);
            constants[4] = 0.3f + 0.7f * ((i * 37) % 100) / 100.0f;
            constants[5] = 0.3f + 0.7f * ((i * 59) % 100) / 100.0f;
            constants[6] = 0.3f + 0.7f * ((i * 83) % 100) / 100.0f;
            constants[7] = 1.0f;
            D3D11_MAPPED_SUBRESOURCE map;
            if (SUCCEEDED(ID3D11DeviceContext_Map(ctx, (ID3D11Resource *)cb, 0, D3D11_MAP_WRITE_DISCARD, 0, &map))) {
                memcpy(map.pData, constants, sizeof constants);
                ID3D11DeviceContext_Unmap(ctx, (ID3D11Resource *)cb, 0);
            }
            ID3D11DeviceContext_Draw(ctx, 6, 0);
        }

        ID3D11DeviceContext_OMSetBlendState(ctx, alpha, blend_factor, 0xffffffff);
        for (int i = 0; i < opt_fill; i++) {
            float angle = (float)scene_time * 0.1f * (i + 1);
            constants[0] = 0.0f;
            constants[1] = 0.0f;
            constants[2] = 1.5f * (float)cos(angle);
            constants[3] = 1.5f * (float)sin(angle);
            constants[4] = 0.2f + 0.1f * i;
            constants[5] = 0.5f;
            constants[6] = 0.9f - 0.1f * i;
            constants[7] = 0.12f;
            D3D11_MAPPED_SUBRESOURCE map;
            if (SUCCEEDED(ID3D11DeviceContext_Map(ctx, (ID3D11Resource *)cb, 0, D3D11_MAP_WRITE_DISCARD, 0, &map))) {
                memcpy(map.pData, constants, sizeof constants);
                ID3D11DeviceContext_Unmap(ctx, (ID3D11Resource *)cb, 0);
            }
            ID3D11DeviceContext_Draw(ctx, 6, 0);
        }

        LARGE_INTEGER before_present;
        QueryPerformanceCounter(&before_present);
        hr = IDXGISwapChain_Present(sc, opt_vsync ? 1 : 0, 0);
        if (FAILED(hr)) return die("D3D11: Present", hr);

        QueryPerformanceCounter(&now);
        if (first_frame) {
            first_frame = 0;
            startup_ms = 1000.0 * (double)(now.QuadPart - launch.QuadPart) / (double)freq.QuadPart;
        }
        if (measuring) {
            work_ms[frames] = 1000.0 * (double)(before_present.QuadPart - previous.QuadPart) / (double)freq.QuadPart;
            frame_ms[frames++] = 1000.0 * (double)(now.QuadPart - previous.QuadPart) / (double)freq.QuadPart;
            int window = (int)((double)(now.QuadPart - measure_start.QuadPart) / (double)freq.QuadPart / WINDOW_SECONDS);
            if (window >= 0 && window < 1024) {
                window_frames[window]++;
                if (window + 1 > window_count) window_count = window + 1;
            }
        }
        previous = now;
    }

    workers_quit = 1;
    for (int i = 0; i < opt_threads; i++) SetEvent(start_event[i]);
    WaitForMultipleObjects(opt_threads, threads, TRUE, 2000);

    if (frames < 10) return die("слишком мало кадров для статистики", frames);

    double sum = 0, sum_squares = 0;
    for (int i = 0; i < frames; i++) sum += frame_ms[i];
    double mean = sum / frames;
    for (int i = 0; i < frames; i++) sum_squares += (frame_ms[i] - mean) * (frame_ms[i] - mean);
    memcpy(sorted_ms, frame_ms, frames * sizeof(double));
    qsort(sorted_ms, frames, sizeof(double), compare_double);
    double median = percentile(frames, 0.5);
    int stutters = 0;
    for (int i = 0; i < frames; i++) if (frame_ms[i] > 2.5 * median && frame_ms[i] > 4.0) stutters++;

    printf("BENCH startup_ms=%.0f\n", startup_ms);
    printf("BENCH measured_s=%.2f\n", measured_s);
    printf("BENCH frames=%d\n", frames);
    printf("BENCH avg_fps=%.2f\n", 1000.0 * frames / sum);
    printf("BENCH low1_fps=%.2f\n", low_fps(frames, 0.01));
    if (frames >= 2000) printf("BENCH low01_fps=%.2f\n", low_fps(frames, 0.001));
    printf("BENCH frame_ms_p50=%.3f\n", median);
    printf("BENCH frame_ms_p95=%.3f\n", percentile(frames, 0.95));
    printf("BENCH frame_ms_p99=%.3f\n", percentile(frames, 0.99));
    printf("BENCH frame_ms_max=%.3f\n", sorted_ms[frames - 1]);
    printf("BENCH frame_ms_stddev=%.3f\n", sqrt(sum_squares / frames));
    printf("BENCH stutters=%d\n", stutters);
    double work_sum = 0;
    for (int i = 0; i < frames; i++) work_sum += work_ms[i];
    memcpy(sorted_ms, work_ms, frames * sizeof(double));
    qsort(sorted_ms, frames, sizeof(double), compare_double);
    printf("BENCH work_ms_avg=%.3f\n", work_sum / frames);
    printf("BENCH work_ms_p50=%.3f\n", percentile(frames, 0.5));
    printf("BENCH work_ms_p99=%.3f\n", percentile(frames, 0.99));
    printf("BENCH present_ms_avg=%.3f\n", (sum - work_sum) / frames);
    // Сколько кадров в секунду давала бы одна только работа на процессоре, без ожидания вывода.
    printf("BENCH work_fps=%.2f\n", 1000.0 * frames / work_sum);
    printf("BENCH window_fps=");
    // Последнее окно обычно неполное, поэтому в ряд не попадает.
    int full_windows = (int)(measured_s / WINDOW_SECONDS);
    if (full_windows > window_count) full_windows = window_count;
    for (int i = 0; i < full_windows; i++) printf("%s%.1f", i ? "," : "", (double)window_frames[i] / WINDOW_SECONDS);
    printf("\n");

    DestroyWindow(hwnd);
    printf("RESULT PASS\n");
    return 0;
}
