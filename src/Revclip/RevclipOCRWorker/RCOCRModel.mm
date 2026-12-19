#import "RCOCRModel.h"

#if defined(__arm64__)
#include <dlfcn.h>
#include <memory>
#define ORT_API_MANUAL_INIT
#include <onnxruntime_cxx_api.h>

namespace {
// 統計送信と端末識別子の生成はライブラリのロードより前に止める。
// ワーカーは一要求で終了する。APIの関数表はプロセス終了まで有効に保つ。
bool loadRuntime(NSURL *runtime) {
    if (setenv("ORT_DISABLE_TELEMETRY", "1", 1) != 0) return false;
    void *handle = dlopen(runtime.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
    if (!handle) return false;
    auto entry = reinterpret_cast<decltype(&OrtGetApiBase)>(dlsym(handle, "OrtGetApiBase"));
    const auto *api = entry ? entry()->GetApi(ORT_API_VERSION) : nullptr;
    if (!api) return false;
    Ort::InitApi(api);
    return true;
}

struct Inference {
    Ort::Env env{ORT_LOGGING_LEVEL_FATAL, "revclip-ocr"};
    Ort::Session session{nullptr};
    std::string input, output;

    explicit Inference(NSData *model) {
        env.DisableTelemetryEvents();
        Ort::SessionOptions options;
        options.SetIntraOpNumThreads(2);
        options.SetInterOpNumThreads(1);
        options.AddConfigEntry("session.intra_op.allow_spinning", "0");
        options.AddConfigEntry("session.inter_op.allow_spinning", "0");
        session = Ort::Session(env, model.bytes, model.length, options);
        Ort::AllocatorWithDefaultOptions allocator;
        input = session.GetInputNameAllocated(0, allocator).get();
        output = session.GetOutputNameAllocated(0, allocator).get();
    }
};
}

@implementation RCOCRModel {
    std::unique_ptr<Inference> _inference;
}

- (nullable instancetype)initWithRuntime:(NSURL *)runtime model:(NSData *)model {
    self = [super init];
    if (!self || !runtime.isFileURL || !model.length) return nil;
    static const bool ready = loadRuntime(runtime);
    if (!ready) return nil;
    try {
        _inference = std::make_unique<Inference>(model);
        return self;
    } catch (...) {
        return nil;
    }
}

- (BOOL)run:(float *)pixels count:(NSInteger)count width:(NSInteger)width height:(NSInteger)height
    classes:(NSInteger)classes consume:(void (NS_NOESCAPE ^)(const float *, NSInteger))consume {
    if (!pixels || width <= 0 || width > 3200 || height <= 0 || height > 1536 ||
        count != 3 * width * height || classes < 1) return NO;
    try {
        auto info = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
        const int64_t shape[] = {1, 3, height, width};
        auto tensor = Ort::Value::CreateTensor<float>(info, pixels, count, shape, 4);
        const char *input = _inference->input.c_str(), *output = _inference->output.c_str();
        auto values = _inference->session.Run(Ort::RunOptions{nullptr}, &input, &tensor, 1, &output, 1);
        auto type = values.front().GetTensorTypeAndShapeInfo();
        if (type.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT) return NO;
        const auto dimensions = type.GetShape();
        if (classes == 1) {
            if (dimensions != std::vector<int64_t>{1, 1, height, width}) return NO;
        } else if (dimensions.size() != 3 || dimensions[0] != 1 || dimensions[1] < 1 ||
                   dimensions[1] > width || dimensions[2] != classes) {
            return NO;
        }
        consume(values.front().GetTensorData<float>(), type.GetElementCount());
        return YES;
    } catch (...) {
        return NO;
    }
}
@end
#endif
