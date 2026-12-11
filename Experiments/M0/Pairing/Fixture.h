#pragma once

#import <Foundation/Foundation.h>

#include "crypto/spake2plus/internal.h"

#include <stdexcept>
#include <string>
#include <vector>

namespace fixture {

// Public P-256 / SHA-256 / HMAC-SHA-256 values from RFC 9383, Appendix C.
inline constexpr char context[] = "SPAKE2+-P256-SHA256-HKDF-SHA256-HMAC-SHA256 Test Vectors";
inline NSString *const w0 = @"bb8e1bbcf3c48f62c08db243652ae55d3e5586053fca77102994f23ad95491b3";
inline NSString *const shareP = @"04ef3bd051bf78a2234ec0df197f7828060fe9856503579bb1733009042c15c0c1de127727f418b5966afadfdd95a6e4591d171056b333dab97a79c7193e341727";
inline NSString *const shareV = @"04c0f65da0d11927bdf5d560c69e1d7d939a05b0e88291887d679fcadea75810fb5cc1ca7494db39e82ff2f50665255d76173e09986ab46742c798a9a68437b048";
inline NSString *const confirmP = @"926cc713504b9b4d76c9162ded04b5493e89109f6d89462cd33adc46fda27527";
inline NSString *const confirmV = @"9747bcc4f8fe9f63defee53ac9b07876d907d55047e6ff2def2e7529089d3e68";
inline NSString *const sharedKey = @"0c5f8ccd1413423a54f6c1fb26ff01534a87f893779c6e68666d772bfd91f3e7";

inline void require(bool condition, const char *failure) {
    if (!condition) throw std::runtime_error(failure);
}

inline std::vector<uint8_t> bytes(NSString *value, size_t count) {
    require([value isKindOfClass:NSString.class] && value.length == 2 * count, "Invalid hex length.");
    auto digit = [](unichar c) -> unsigned {
        if (c >= '0' && c <= '9') return c - '0';
        if (c >= 'a' && c <= 'f') return c - 'a' + 10;
        throw std::runtime_error("Invalid hex digit.");
    };
    std::vector<uint8_t> answer(count);
    for (size_t i = 0; i < count; ++i) {
        answer[i] = (digit([value characterAtIndex:2 * i]) << 4) | digit([value characterAtIndex:2 * i + 1]);
    }
    return answer;
}

inline NSString *hex(bssl::Span<const uint8_t> bytes) {
    constexpr char digits[] = "0123456789abcdef";
    std::string text;
    for (uint8_t b : bytes) {
        text.push_back(digits[b >> 4]);
        text.push_back(digits[b & 15]);
    }
    return [NSString stringWithUTF8String:text.c_str()];
}

inline bool isID(id value) {
    return [value isKindOfClass:NSString.class] && [[NSUUID alloc] initWithUUIDString:value] != nil;
}

inline NSURL *file(NSURL *directory, NSString *kind) {
    return [directory URLByAppendingPathComponent:[kind stringByAppendingPathExtension:@"json"]];
}

inline NSDictionary *read(NSURL *directory, NSString *kind, NSString *runID = nil) {
    NSData *data = [NSData dataWithContentsOfURL:file(directory, kind)];
    require(data && data.length <= 4096, "Missing or oversized exchange file.");
    id message = [NSJSONSerialization JSONObjectWithData:data options:0 error:nullptr];
    require([message isKindOfClass:NSDictionary.class] && [message[@"kind"] isEqual:kind], "Invalid exchange file.");
    require(isID(message[@"runID"]) && (!runID || [message[@"runID"] isEqual:runID]), "Run ID mismatch.");
    if (![kind isEqual:@"offer"]) require(isID(message[@"deviceID"]), "Missing device receipt ID.");
    return message;
}

inline void write(NSURL *directory, NSDictionary *message) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:message options:NSJSONWritingSortedKeys error:nullptr];
    require(data && [data writeToURL:file(directory, message[@"kind"]) options:NSDataWritingAtomic error:nullptr],
            "Could not write exchange file.");
}

inline NSString *timestamp() {
    return [[NSISO8601DateFormatter new] stringFromDate:[NSDate date]];
}

}  // namespace fixture
