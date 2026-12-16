// metalc <deployment-target> <source.metal> <out.metallib>
//
// Compile one flattened Metal translation unit with the macOS runtime Metal
// compiler and write it as an executable .metallib, the file `xcrun metal` and
// `xcrun metallib` would produce. Exit 2 when the unit needs a newer Metal
// language than this macOS runs.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/message.h>
#include <string.h>

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 4) {
            fprintf(stderr, "usage: metalc <deployment-target> <source.metal> <out.metallib>\n");
            return 1;
        }
        NSString *target = @(argv[1]);
        int major = target.intValue, minor = 0;
        NSArray *parts = [target componentsSeparatedByString:@"."];
        if (parts.count > 1) minor = [parts[1] intValue];

        MTLCompileOptions *options = [MTLCompileOptions new];
        options.mathMode = MTLMathModeSafe;  // -fno-fast-math
        // The runtime default follows the SDK the process was linked against, so pin
        // what `metal -mmacosx-version-min=<target>` uses.
        if (major >= 26) {
            if (@available(macOS 26.0, *)) {
                options.languageVersion = MTLLanguageVersion4_0;
            } else {
                fprintf(stderr, "metalc: %s needs Metal 4 (macOS 26)\n", argv[2]);
                return 2;
            }
        } else {
            options.languageVersion = major >= 15 ? MTLLanguageVersion3_2
                                    : major >= 14 ? MTLLanguageVersion3_1
                                                  : MTLLanguageVersion3_0;
        }

        NSError *error = nil;
        NSString *source = [NSString stringWithContentsOfFile:@(argv[2]) encoding:NSUTF8StringEncoding error:&error];
        if (!source) {
            fprintf(stderr, "metalc: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLLibrary> library = [device newLibraryWithSource:source options:options error:&error];
        if (!library) {
            fprintf(stderr, "%s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        // _MTLLibrary keeps the AIR container it got from the compiler service;
        // -serializeToURL:error: is public only on MTLDynamicLibrary.
        NSData *data = ((id (*)(id, SEL))objc_msgSend)(library, sel_registerName("libraryDataContents"));
        if (data.length < 24 || memcmp(data.bytes, "MTLB", 4) != 0) {
            fprintf(stderr, "metalc: the compiler did not return a metallib\n");
            return 1;
        }
        NSMutableData *out = [data mutableCopy];
        uint16_t version[2] = {(uint16_t)major, (uint16_t)minor};  // header: minimum OS, as Xcode writes it
        [out replaceBytesInRange:NSMakeRange(12, 4) withBytes:version];
        if (![out writeToFile:@(argv[3]) options:NSDataWritingAtomic error:&error]) {
            fprintf(stderr, "metalc: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
    }
    return 0;
}
