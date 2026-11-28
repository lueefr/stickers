#include <jni.h>
#include <android/log.h>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include <vector>

#include "src/webp/demux.h"
#include "src/webp/encode.h"
#include "src/webp/mux.h"

#define LOG_TAG "AnimatedWebPCrop"
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

namespace {

constexpr int kOutputDimension = 512;
constexpr double kPi = 3.14159265358979323846;

uint8_t sampleChannel(
        const uint8_t *pixels,
        int width,
        int height,
        double x,
        double y,
        int channel) {
    const double pixelX = x - 0.5;
    const double pixelY = y - 0.5;
    const int x0 = static_cast<int>(std::floor(pixelX));
    const int y0 = static_cast<int>(std::floor(pixelY));
    const double fx = pixelX - x0;
    const double fy = pixelY - y0;

    const int x1 = std::max(0, std::min(width - 1, x0 + 1));
    const int y1 = std::max(0, std::min(height - 1, y0 + 1));
    const int sx0 = std::max(0, std::min(width - 1, x0));
    const int sy0 = std::max(0, std::min(height - 1, y0));

    const double p00 = pixels[(sy0 * width + sx0) * 4 + channel];
    const double p10 = pixels[(sy0 * width + x1) * 4 + channel];
    const double p01 = pixels[(y1 * width + sx0) * 4 + channel];
    const double p11 = pixels[(y1 * width + x1) * 4 + channel];

    const double top = p00 + (p10 - p00) * fx;
    const double bottom = p01 + (p11 - p01) * fx;
    return static_cast<uint8_t>(std::max(0.0, std::min(255.0, std::round(top + (bottom - top) * fy))));
}

bool transformFrame(
        const uint8_t *source,
        int sourceWidth,
        int sourceHeight,
        std::vector<uint8_t> &output,
        double cropLeft,
        double cropTop,
        double cropRight,
        double cropBottom,
        bool hasCropRect,
        double rotationDegrees,
        bool stretchToSquare) {
    const double radians = rotationDegrees * kPi / 180.0;
    const double cosine = std::cos(radians);
    const double sine = std::sin(radians);
    const double rotatedWidth =
            std::ceil(std::abs(cosine) * sourceWidth + std::abs(sine) * sourceHeight);
    const double rotatedHeight =
            std::ceil(std::abs(sine) * sourceWidth + std::abs(cosine) * sourceHeight);

    double left = hasCropRect ? cropLeft : 0.0;
    double top = hasCropRect ? cropTop : 0.0;
    double right = hasCropRect ? cropRight : rotatedWidth;
    double bottom = hasCropRect ? cropBottom : rotatedHeight;

    left = std::max(0.0, std::min(rotatedWidth, left));
    top = std::max(0.0, std::min(rotatedHeight, top));
    right = std::max(left, std::min(rotatedWidth, right));
    bottom = std::max(top, std::min(rotatedHeight, bottom));

    const double cropWidth = right - left;
    const double cropHeight = bottom - top;
    if (cropWidth < 1.0 || cropHeight < 1.0) return false;

    double destinationWidth = kOutputDimension;
    double destinationHeight = kOutputDimension;
    if (!stretchToSquare) {
        const double scale = std::min(
                kOutputDimension / cropWidth,
                kOutputDimension / cropHeight);
        destinationWidth = cropWidth * scale;
        destinationHeight = cropHeight * scale;
    }
    const double destinationLeft = (kOutputDimension - destinationWidth) / 2.0;
    const double destinationTop = (kOutputDimension - destinationHeight) / 2.0;

    std::fill(output.begin(), output.end(), 0);

    for (int y = 0; y < kOutputDimension; ++y) {
        const double outputY = y + 0.5;
        if (outputY < destinationTop || outputY >= destinationTop + destinationHeight) continue;

        const double rotatedY = top +
                ((outputY - destinationTop) / destinationHeight) * cropHeight;
        const double centeredY = rotatedY - rotatedHeight / 2.0;

        for (int x = 0; x < kOutputDimension; ++x) {
            const double outputX = x + 0.5;
            if (outputX < destinationLeft || outputX >= destinationLeft + destinationWidth) continue;

            const double rotatedX = left +
                    ((outputX - destinationLeft) / destinationWidth) * cropWidth;
            const double centeredX = rotatedX - rotatedWidth / 2.0;

            // Map the point back through the inverse rotation into the source frame.
            const double sourceX = cosine * centeredX + sine * centeredY + sourceWidth / 2.0;
            const double sourceY = -sine * centeredX + cosine * centeredY + sourceHeight / 2.0;
            if (sourceX < 0.0 || sourceY < 0.0 ||
                sourceX >= sourceWidth || sourceY >= sourceHeight) {
                continue;
            }

            const int outputOffset = (y * kOutputDimension + x) * 4;
            for (int channel = 0; channel < 4; ++channel) {
                output[outputOffset + channel] =
                        sampleChannel(source, sourceWidth, sourceHeight, sourceX, sourceY, channel);
            }
        }
    }
    return true;
}

}  // namespace

extern "C" {

JNIEXPORT jbyteArray JNICALL
Java_de_loicezt_stickers_video_LibWebP_nativeTransformAnimated(
        JNIEnv *env,
        jobject,
        jbyteArray inputData,
        jfloat cropLeft,
        jfloat cropTop,
        jfloat cropRight,
        jfloat cropBottom,
        jboolean hasCropRect,
        jfloat rotationDegrees,
        jboolean stretchToSquare,
        jfloat quality) {
    if (inputData == nullptr) return nullptr;

    const jsize inputSize = env->GetArrayLength(inputData);
    if (inputSize <= 0) return nullptr;

    std::vector<uint8_t> input(static_cast<size_t>(inputSize));
    jbyte *inputBytes = env->GetByteArrayElements(inputData, nullptr);
    if (inputBytes == nullptr) return nullptr;
    std::memcpy(input.data(), inputBytes, static_cast<size_t>(inputSize));
    env->ReleaseByteArrayElements(inputData, inputBytes, JNI_ABORT);

    WebPData webpData;
    WebPDataInit(&webpData);
    webpData.bytes = input.data();
    webpData.size = input.size();

    WebPAnimDecoderOptions decoderOptions;
    if (!WebPAnimDecoderOptionsInit(&decoderOptions)) {
        LOGE("Could not initialize animated WebP decoder options.");
        return nullptr;
    }
    decoderOptions.color_mode = MODE_RGBA;
    decoderOptions.use_threads = 1;

    WebPAnimDecoder *decoder = WebPAnimDecoderNew(&webpData, &decoderOptions);
    if (decoder == nullptr) {
        LOGE("Could not decode animated WebP input.");
        return nullptr;
    }

    WebPAnimInfo animationInfo;
    if (!WebPAnimDecoderGetInfo(decoder, &animationInfo) ||
        animationInfo.canvas_width == 0 || animationInfo.canvas_height == 0) {
        LOGE("Could not read animated WebP dimensions.");
        WebPAnimDecoderDelete(decoder);
        return nullptr;
    }

    WebPAnimEncoderOptions encoderOptions;
    if (!WebPAnimEncoderOptionsInit(&encoderOptions)) {
        LOGE("Could not initialize animated WebP encoder options.");
        WebPAnimDecoderDelete(decoder);
        return nullptr;
    }
    encoderOptions.anim_params.bgcolor = 0;
    encoderOptions.anim_params.loop_count = static_cast<int>(animationInfo.loop_count);

    WebPAnimEncoder *encoder =
            WebPAnimEncoderNew(kOutputDimension, kOutputDimension, &encoderOptions);
    if (encoder == nullptr) {
        LOGE("Could not create animated WebP encoder.");
        WebPAnimDecoderDelete(decoder);
        return nullptr;
    }

    WebPConfig config;
    if (!WebPConfigInit(&config)) {
        LOGE("Could not initialize WebP encoding settings.");
        WebPAnimEncoderDelete(encoder);
        WebPAnimDecoderDelete(decoder);
        return nullptr;
    }
    config.lossless = 0;
    config.quality = std::max(0.0f, std::min(100.0f, quality));
    config.method = 4;
    config.alpha_compression = 1;
    config.alpha_quality = 100;
    config.thread_level = 1;
    if (!WebPValidateConfig(&config)) {
        LOGE("Invalid animated WebP encoding settings.");
        WebPAnimEncoderDelete(encoder);
        WebPAnimDecoderDelete(decoder);
        return nullptr;
    }

    std::vector<uint8_t> framePixels(
            static_cast<size_t>(kOutputDimension) * kOutputDimension * 4);
    uint8_t *decodedFrame = nullptr;
    int frameEndTimestamp = 0;
    int frameStartTimestamp = 0;
    int frameCount = 0;
    bool success = true;

    while (WebPAnimDecoderHasMoreFrames(decoder)) {
        if (!WebPAnimDecoderGetNext(decoder, &decodedFrame, &frameEndTimestamp) ||
            decodedFrame == nullptr) {
            LOGE("Could not decode the next animated WebP frame.");
            success = false;
            break;
        }

        int nextTimestamp = frameEndTimestamp;
        if (nextTimestamp <= frameStartTimestamp) nextTimestamp = frameStartTimestamp + 1;

        if (!transformFrame(
                decodedFrame,
                static_cast<int>(animationInfo.canvas_width),
                static_cast<int>(animationInfo.canvas_height),
                framePixels,
                cropLeft,
                cropTop,
                cropRight,
                cropBottom,
                hasCropRect == JNI_TRUE,
                rotationDegrees,
                stretchToSquare == JNI_TRUE)) {
            LOGE("The selected animated WebP crop area is invalid.");
            success = false;
            break;
        }

        WebPPicture picture;
        if (!WebPPictureInit(&picture)) {
            LOGE("Could not initialize an animated WebP frame.");
            success = false;
            break;
        }
        picture.width = kOutputDimension;
        picture.height = kOutputDimension;
        picture.use_argb = 1;

        if (!WebPPictureImportRGBA(&picture, framePixels.data(), kOutputDimension * 4) ||
            !WebPAnimEncoderAdd(encoder, &picture, frameStartTimestamp, &config)) {
            LOGE("Could not encode animated WebP frame: %s", WebPAnimEncoderGetError(encoder));
            WebPPictureFree(&picture);
            success = false;
            break;
        }

        WebPPictureFree(&picture);
        frameStartTimestamp = nextTimestamp;
        ++frameCount;
    }

    int durationMs = 0;
    const WebPDemuxer *demuxer = WebPAnimDecoderGetDemuxer(decoder);
    if (demuxer != nullptr) durationMs = WebPDemuxGetI(demuxer, WEBP_FF_DURATION);
    // The decoder timestamps are cumulative frame-end times, so after the
    // loop frameStartTimestamp already equals the animation's total duration.
    const int endTimestamp = durationMs > frameStartTimestamp
            ? durationMs
            : frameStartTimestamp;
    if (success && frameCount > 0 &&
        !WebPAnimEncoderAdd(encoder, nullptr, endTimestamp, nullptr)) {
        LOGE("Could not finish animated WebP encoding: %s", WebPAnimEncoderGetError(encoder));
        success = false;
    }

    WebPData outputData;
    WebPDataInit(&outputData);
    if (success && frameCount > 0 && !WebPAnimEncoderAssemble(encoder, &outputData)) {
        LOGE("Could not assemble animated WebP output: %s", WebPAnimEncoderGetError(encoder));
        success = false;
    }

    jbyteArray result = nullptr;
    if (success && outputData.bytes != nullptr && outputData.size > 0 &&
        outputData.size <= static_cast<size_t>(std::numeric_limits<jsize>::max())) {
        result = env->NewByteArray(static_cast<jsize>(outputData.size));
        if (result != nullptr) {
            env->SetByteArrayRegion(
                    result,
                    0,
                    static_cast<jsize>(outputData.size),
                    reinterpret_cast<const jbyte *>(outputData.bytes));
        }
    }

    WebPDataClear(&outputData);
    WebPAnimEncoderDelete(encoder);
    WebPAnimDecoderDelete(decoder);
    if (!success || frameCount == 0) return nullptr;
    return result;
}

}  // extern "C"
