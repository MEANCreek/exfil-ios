//
//  Logger.m
//  Moonlight
//
//  Created by Diego Waxemberg on 2/10/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "Logger.h"
#include <arpa/inet.h>

static LogLevel LoggerLogLevel = LOG_I;

void LogTagv(LogLevel level, NSString* tag, NSString* fmt, va_list args);

void Log(LogLevel level, NSString* fmt, ...) {
    va_list args;
    va_start(args, fmt);
    LogTagv(level, NULL, fmt, args);
    va_end(args);
}

void LogTag(LogLevel level, NSString* tag, NSString* fmt, ...) {
    va_list args;
    va_start(args, fmt);
    LogTagv(level, tag, fmt, args);
    va_end(args);
}

void LogTagv(LogLevel level, NSString* tag, NSString* fmt, va_list args) {
    NSString* levelPrefix = @"";
    
    if (level < LoggerLogLevel) {
        return;
    }
    
    switch(level) {
        case LOG_D:
            levelPrefix = PRFX_DEBUG;
            break;
        case LOG_I:
            levelPrefix = PRFX_INFO;
            break;
        case LOG_W:
            levelPrefix = PRFX_WARN;
            break;
        case LOG_E:
            levelPrefix = PRFX_ERROR;
            break;
        default:
            levelPrefix = @"";
            assert(false);
            break;
    }
    NSString* prefixedString;
    if (tag) {
        prefixedString = [NSString stringWithFormat:@"%@ (%@) %@", levelPrefix, tag, fmt];
    } else {
        prefixedString = [NSString stringWithFormat:@"%@ %@", levelPrefix, fmt];
    }
    NSLogv(prefixedString, args);
}

// ---------------------------------------------------------------- Exfil: reports

#define REPORT_LINES 400

static NSMutableArray<NSString*>* reportLines;
static NSMutableString* reportPart;   // a library line still being written
static NSString* reportLast;          // the newest line, digits aside, to fold repeats
static int reportRepeats;

static NSObject* ExfilReportLock(void) {
    static NSObject* lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [[NSObject alloc] init];
        reportLines = [NSMutableArray array];
        reportPart = [NSMutableString string];
    });
    return lock;
}

/// Under the lock
static void ExfilReportAdd(NSString* line) {
    line = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (line.length == 0) return;
    static NSDateFormatter* clock;
    if (clock == nil) {
        clock = [[NSDateFormatter alloc] init];
        clock.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        clock.dateFormat = @"HH:mm:ss.SSS";
    }
    // The same thing over and over (lost packets) would push out what led up to it
    NSString* shape = [[line componentsSeparatedByCharactersInSet:NSCharacterSet.decimalDigitCharacterSet] componentsJoinedByString:@""];
    if ([shape isEqualToString:reportLast]) {
        reportRepeats++;
        [reportLines removeLastObject];
    } else {
        reportLast = shape;
        reportRepeats = 0;
    }
    NSString* more = reportRepeats > 0 ? [NSString stringWithFormat:@" (and %d like it before)", reportRepeats] : @"";
    [reportLines addObject:[NSString stringWithFormat:@"%@ %@%@", [clock stringFromDate:[NSDate date]], ExfilReportRedact(line), more]];
    if (reportLines.count > REPORT_LINES) [reportLines removeObjectAtIndex:0];
}

void LogForReport(LogLevel level, NSString* fmt, ...) {
    va_list args;
    va_start(args, fmt);
    NSString* line = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    Log(level, @"%@", line);
    if (level < LoggerLogLevel || [line hasPrefix:@"Rumble "] || [line hasPrefix:@"Trigger rumble "]) return;
    @synchronized (ExfilReportLock()) {
        ExfilReportAdd(level >= LOG_W ? [@"! " stringByAppendingString:line] : line);
    }
}

void ExfilReportNote(const char* text) {
    NSString* part = [NSString stringWithUTF8String:text];
    if (part == nil) return;
    @synchronized (ExfilReportLock()) {
        [reportPart appendString:part];
        if (![part hasSuffix:@"\n"] && reportPart.length < 2000) return;
        for (NSString* line in [reportPart componentsSeparatedByString:@"\n"]) ExfilReportAdd(line);
        [reportPart setString:@""];
    }
}

NSArray<NSString*>* ExfilReportLines(void) {
    @synchronized (ExfilReportLock()) {
        return [reportLines copy];
    }
}

/// An address as what it is ("home", "Tailscale"), which is the part that helps. nil if it isn't one.
static NSString* ExfilReportAddressKind(NSString* text) {
    struct in_addr v4;
    if (inet_pton(AF_INET, text.UTF8String, &v4) == 1) {
        uint32_t ip = ntohl(v4.s_addr);
        if ((ip & 0xFF000000) == 0x0A000000 || (ip & 0xFFF00000) == 0xAC100000 ||
            (ip & 0xFFFF0000) == 0xC0A80000 || (ip & 0xFFFF0000) == 0xA9FE0000) return @"[home address]";
        if ((ip & 0xFFC00000) == 0x64400000) return @"[Tailscale address]";
        return @"[internet address]";
    }
    struct in6_addr v6;
    if (inet_pton(AF_INET6, text.UTF8String, &v6) == 1) return @"[IPv6 address]";
    return nil;
}

NSString* ExfilReportRedact(NSString* text) {
    static NSRegularExpression *addresses, *names, *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        addresses = [NSRegularExpression regularExpressionWithPattern:@"(?<![\\w.:])(?:[0-9]{1,3}(?:\\.[0-9]{1,3}){3}|[0-9A-Fa-f]{0,4}(?::[0-9A-Fa-f]{0,4}){2,7}(?:\\.?[0-9]{1,3}){0,4})" options:0 error:nil];
        names = [NSRegularExpression regularExpressionWithPattern:@"(?<=getaddrinfo\\()[^)]*|(?<=for host: ).*|[\\w-]+(?:\\.[\\w-]+)*\\.(?:local|lan|home|internal|arpa|ts\\.net|net|com|org|io|dev|me)\\b" options:NSRegularExpressionCaseInsensitive error:nil];
        keys = [NSRegularExpression regularExpressionWithPattern:@"\\b(?:[0-9A-Fa-f]{16,}|[0-9A-Fa-f]{8}-[0-9A-Fa-f-]{27})\\b" options:0 error:nil];
    });
    if (text == nil) return @"";
    NSMutableString* out = [text mutableCopy];
    for (NSTextCheckingResult* m in [addresses matchesInString:out options:0 range:NSMakeRange(0, out.length)].reverseObjectEnumerator) {
        NSString* kind = ExfilReportAddressKind([out substringWithRange:m.range]);
        if (kind != nil) [out replaceCharactersInRange:m.range withString:kind];
    }
    [names replaceMatchesInString:out options:0 range:NSMakeRange(0, out.length) withTemplate:@"[name]"];
    [keys replaceMatchesInString:out options:0 range:NSMakeRange(0, out.length) withTemplate:@"[id]"];
    return out;
}
