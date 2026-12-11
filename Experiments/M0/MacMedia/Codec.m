#import <AVFoundation/AVFoundation.h>
#import <Metal/Metal.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#import <VideoToolbox/VideoToolbox.h>

// Standalone physical-device experiment. Its only input is the card generated below.
enum { Width = 640, Height = 360 };
typedef struct { uint8_t blue, green, red, alpha; } Pixel;
static const Pixel corners[] = {
    {0, 0, 255, 255}, {0, 255, 0, 255}, {255, 0, 0, 255}, {0, 255, 255, 255}
};

static void require(BOOL ok, const char *step) {
    if (!ok) {
        fprintf(stderr, "FAIL %s\n", step);
        exit(EXIT_FAILURE);
    }
}

static void check(OSStatus status, const char *step) {
    if (status != noErr) {
        fprintf(stderr, "FAIL %s status=%d\n", step, (int)status);
        exit(EXIT_FAILURE);
    }
}

static NSDictionary *pixelAttributes(void) {
    return @{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
             (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
             (id)kCVPixelBufferMetalCompatibilityKey: @YES};
}

static CVPixelBufferRef newCard(void) {
    CVPixelBufferRef card = NULL;
    check(CVPixelBufferCreate(NULL, Width, Height, kCVPixelFormatType_32BGRA,
                              (__bridge CFDictionaryRef)pixelAttributes(), &card), "create card");
    check(CVPixelBufferLockBaseAddress(card, 0), "lock card");
    uint8_t *base = CVPixelBufferGetBaseAddress(card);
    for (size_t y = 0; y < Height; y++) {
        Pixel *row = (Pixel *)(base + y * CVPixelBufferGetBytesPerRow(card));
        for (size_t x = 0; x < Width; x++) {
            row[x] = corners[(y >= Height / 2 ? 2 : 0) + (x >= Width / 2 ? 1 : 0)];
        }
    }
    check(CVPixelBufferUnlockBaseAddress(card, 0), "unlock card");
    CVBufferSetAttachment(card, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2,
                          kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(card, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2,
                          kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(card, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                          kCVAttachmentMode_ShouldPropagate);
    return card;
}

static void requireHardware(VTSessionRef session, CFStringRef key, const char *name) {
    CFTypeRef reported = NULL;
    check(VTSessionCopyProperty(session, key, NULL, &reported), name);
    require(reported && CFEqual(reported, kCFBooleanTrue), name);
    CFRelease(reported);
    printf("%s=true\n", name);
}

static CMSampleBufferRef encode(CVPixelBufferRef card) {
    VTCompressionSessionRef encoder = NULL;
    NSDictionary *spec = @{(id)kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: @YES};
    check(VTCompressionSessionCreate(NULL, Width, Height, kCMVideoCodecType_H264,
                                     (__bridge CFDictionaryRef)spec, (__bridge CFDictionaryRef)pixelAttributes(),
                                     NULL, NULL, NULL, &encoder), "create hardware H.264 encoder");
    check(VTSessionSetProperty(encoder, kVTCompressionPropertyKey_RealTime, kCFBooleanTrue), "encoder real time");
    check(VTSessionSetProperty(encoder, kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
          "disable frame reordering");
    check(VTSessionSetProperty(encoder, kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2),
          "set Rec.709 primaries");
    check(VTSessionSetProperty(encoder, kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
          "set Rec.709 transfer");
    check(VTSessionSetProperty(encoder, kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
          "set Rec.709 matrix");
    check(VTCompressionSessionPrepareToEncodeFrames(encoder), "prepare encoder");

    __block CMSampleBufferRef compressed = NULL;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    NSDictionary *options = @{(id)kVTEncodeFrameOptionKey_ForceKeyFrame: @YES};
    check(VTCompressionSessionEncodeFrameWithOutputHandler(
        encoder, card, kCMTimeZero, CMTimeMake(1, 1), (__bridge CFDictionaryRef)options, NULL,
        ^(OSStatus status, VTEncodeInfoFlags flags, CMSampleBufferRef sample) {
            check(status, "encode callback");
            require(sample && !(flags & kVTEncodeInfo_FrameDropped), "encoded frame");
            compressed = (CMSampleBufferRef)CFRetain(sample);
            dispatch_semaphore_signal(done);
        }), "submit card");
    check(VTCompressionSessionCompleteFrames(encoder, kCMTimeInvalid), "complete encoder");
    require(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0,
            "encode callback timeout");
    requireHardware(encoder, kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder, "encoder_hardware");
    require(CMSampleBufferDataIsReady(compressed) && CMSampleBufferGetTotalSampleSize(compressed) > 0
            && CMFormatDescriptionGetMediaSubType(CMSampleBufferGetFormatDescription(compressed)) == kCMVideoCodecType_H264,
            "H.264 bitstream");
    VTCompressionSessionInvalidate(encoder);
    CFRelease(encoder);
    return compressed;
}

static CVPixelBufferRef decode(CMSampleBufferRef sample) {
    VTDecompressionSessionRef decoder = NULL;
    NSDictionary *spec = @{(id)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: @YES};
    check(VTDecompressionSessionCreate(NULL, CMSampleBufferGetFormatDescription(sample), (__bridge CFDictionaryRef)spec,
                                       (__bridge CFDictionaryRef)pixelAttributes(), NULL, &decoder), "create hardware decoder");
    __block CVPixelBufferRef decoded = NULL;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    check(VTDecompressionSessionDecodeFrameWithOutputHandler(
        decoder, sample, 0, NULL,
        ^(OSStatus status, VTDecodeInfoFlags flags, CVImageBufferRef image, CMTime pts, CMTime duration) {
            (void)pts;
            (void)duration;
            check(status, "decode callback");
            require(image && !(flags & kVTDecodeInfo_FrameDropped), "decoded frame");
            decoded = CVPixelBufferRetain(image);
            dispatch_semaphore_signal(done);
        }), "submit encoded sample");
    check(VTDecompressionSessionWaitForAsynchronousFrames(decoder), "complete decoder");
    require(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0,
            "decode callback timeout");
    requireHardware(decoder, kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder, "decoder_hardware");
    VTDecompressionSessionInvalidate(decoder);
    CFRelease(decoder);
    return decoded;
}

static void checkCorners(const char *stage, const uint8_t *bytes, size_t stride, size_t width, size_t height) {
    require(bytes && stride >= width * sizeof(Pixel), "BGRA layout");
    int maxError = 0;
    for (size_t i = 0; i < 4; i++) {
        size_t x = (i % 2 ? 3 : 1) * width / 4;
        size_t y = (i / 2 ? 3 : 1) * height / 4;
        Pixel actual = ((const Pixel *)(bytes + y * stride))[x];
        maxError = MAX(maxError, abs(actual.red - corners[i].red));
        maxError = MAX(maxError, abs(actual.green - corners[i].green));
        maxError = MAX(maxError, abs(actual.blue - corners[i].blue));
    }
    printf("%s_size=%zux%zu max_rgb_channel_error=%d\n", stage, width, height, maxError);
    require(maxError <= 32, "decoded corner colors or orientation");
    printf("%s_corners=red,green,blue,yellow (TL,TR,BL,BR)\n", stage);
}

static void checkGPUScale(CVPixelBufferRef decoded) {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    require(device && MPSSupportsMTLDevice(device), "Metal device");
    CVMetalTextureCacheRef cache = NULL;
    CVMetalTextureRef source = NULL;
    check(CVMetalTextureCacheCreate(NULL, NULL, device, NULL, &cache), "create Metal texture cache");
    check(CVMetalTextureCacheCreateTextureFromImage(NULL, cache, decoded, NULL, MTLPixelFormatBGRA8Unorm,
                                                    Width, Height, 0, &source), "use decoded surface as Metal texture");
    size_t width = Width / 2, height = Height / 2;
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                    width:width height:height mipmapped:NO];
    desc.storageMode = MTLStorageModePrivate;
    desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> target = [device newTextureWithDescriptor:desc];
    size_t stride = (width * sizeof(Pixel) + 255) & ~(size_t)255;
    id<MTLBuffer> pixels = [device newBufferWithLength:stride * height options:MTLResourceStorageModeShared];
    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTLCommandBuffer> commands = [queue commandBuffer];
    require(target && pixels && commands && CVMetalTextureGetTexture(source), "Metal scale resources");
    MPSImageBilinearScale *scale = [[MPSImageBilinearScale alloc] initWithDevice:device];
    [scale encodeToCommandBuffer:commands sourceTexture:CVMetalTextureGetTexture(source) destinationTexture:target];
    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    [blit copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(width, height, 1) toBuffer:pixels destinationOffset:0
    destinationBytesPerRow:stride destinationBytesPerImage:stride * height];
    [blit endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    require(commands.status == MTLCommandBufferStatusCompleted, "complete GPU scale and readback");
    checkCorners("metal", pixels.contents, stride, width, height);
    CFRelease(source);
    CFRelease(cache);
}

static NSData *sampleBytes(CMSampleBufferRef sample) {
    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sample);
    require(block != NULL, "compressed data buffer");
    NSMutableData *bytes = [NSMutableData dataWithLength:CMBlockBufferGetDataLength(block)];
    check(CMBlockBufferCopyDataBytes(block, 0, bytes.length, bytes.mutableBytes), "copy compressed data");
    return bytes;
}

static void writeCard(CMSampleBufferRef encoded, NSURL *url) {
    require([url.pathExtension isEqual:@"mov"] && ![NSFileManager.defaultManager fileExistsAtPath:url.path],
            "supply a new .mov path");
    NSString *temporaryName = [NSString stringWithFormat:@".m0-%@.mov", NSUUID.UUID.UUIDString];
    NSURL *staged = [url.URLByDeletingLastPathComponent URLByAppendingPathComponent:temporaryName];
    atexit_b(^{ unlink(staged.fileSystemRepresentation); });
    AVAssetWriter *writer = [[AVAssetWriter alloc] initWithURL:staged fileType:AVFileTypeQuickTimeMovie error:nil];
    AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:nil
                                                                 sourceFormatHint:CMSampleBufferGetFormatDescription(encoded)];
    require(writer && [writer canAddInput:input], "create movie writer");
    [writer addInput:input];
    require([writer startWriting], "start movie");
    [writer startSessionAtSourceTime:kCMTimeZero];
    require([input appendSampleBuffer:encoded], "store encoded sample");
    [input markAsFinished];
    dispatch_semaphore_t finished = dispatch_semaphore_create(0);
    [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(finished); }];
    require(dispatch_semaphore_wait(finished, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) == 0
            && writer.status == AVAssetWriterStatusCompleted, "finish movie");

    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:staged options:nil];
    dispatch_semaphore_t loaded = dispatch_semaphore_create(0);
    __block AVAssetTrack *video = nil;
    [asset loadTracksWithMediaType:AVMediaTypeVideo completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *error) {
        if (!error && tracks.count == 1) video = tracks.firstObject;
        dispatch_semaphore_signal(loaded);
    }];
    require(dispatch_semaphore_wait(loaded, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) == 0
            && video, "read recorded video track");
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
    AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:video outputSettings:nil];
    require(reader && [reader canAddOutput:output], "create movie reader");
    [reader addOutput:output];
    require([reader startReading], "start movie reader");
    size_t sampleCount = 0;
    CMSampleBufferRef saved;
    while ((saved = [output copyNextSampleBuffer])) {
        // AVAssetReader also emits zero-sample edit and end markers.
        if (CMSampleBufferGetNumSamples(saved) > 0) {
            CMFormatDescriptionRef format = CMSampleBufferGetFormatDescription(saved);
            NSDictionary *color = (__bridge NSDictionary *)CMFormatDescriptionGetExtensions(format);
            require([color[(id)kCMFormatDescriptionExtension_ColorPrimaries] isEqual:(id)kCVImageBufferColorPrimaries_ITU_R_709_2]
                    && [color[(id)kCMFormatDescriptionExtension_TransferFunction] isEqual:(id)kCVImageBufferTransferFunction_ITU_R_709_2]
                    && [color[(id)kCMFormatDescriptionExtension_YCbCrMatrix] isEqual:(id)kCVImageBufferYCbCrMatrix_ITU_R_709_2],
                    "stored Rec.709 color tags");
            require(CMSampleBufferGetNumSamples(saved) == 1 && [sampleBytes(encoded) isEqual:sampleBytes(saved)]
                    && CMTimeCompare(CMSampleBufferGetDuration(saved), CMTimeMake(1, 1)) == 0,
                    "one-second H.264 sample matches encoder");
            sampleCount++;
        }
        CFRelease(saved);
    }
    require(sampleCount == 1 && reader.status == AVAssetReaderStatusCompleted, "one identical H.264 sample in movie");
    require(renamex_np(staged.fileSystemRepresentation, url.fileSystemRepresentation, RENAME_EXCL) == 0, "publish verified movie");
    puts("movie_verified=one_identical_h264_sample color_tags=rec709");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        require(argc == 1 || (argc == 3 && !strcmp(argv[1], "--write-card")), "usage: codec [--write-card new.mov]");
        CVPixelBufferRef card = newCard();
        CMSampleBufferRef encoded = encode(card);
        CVPixelBufferRelease(card);
        CVPixelBufferRef decoded = decode(encoded);
        require(CVPixelBufferGetWidth(decoded) == Width && CVPixelBufferGetHeight(decoded) == Height
                && CVPixelBufferGetPixelFormatType(decoded) == kCVPixelFormatType_32BGRA, "decoded geometry and format");
        check(CVPixelBufferLockBaseAddress(decoded, kCVPixelBufferLock_ReadOnly), "lock decoder output");
        checkCorners("decoded", CVPixelBufferGetBaseAddress(decoded), CVPixelBufferGetBytesPerRow(decoded), Width, Height);
        check(CVPixelBufferUnlockBaseAddress(decoded, kCVPixelBufferLock_ReadOnly), "unlock decoder output");
        checkGPUScale(decoded);
        CVPixelBufferRelease(decoded);
        if (argc == 3) writeCard(encoded, [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[2]]]);
        CFRelease(encoded);
    }
    return EXIT_SUCCESS;
}
