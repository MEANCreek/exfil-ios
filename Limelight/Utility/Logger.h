//
//  Logger.h
//  Moonlight
//
//  Created by Diego Waxemberg on 2/10/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#ifndef Limelight_Logger_h
#define Limelight_Logger_h

#import <stdarg.h>

typedef enum {
    LOG_D,
    LOG_I,
    LOG_W,
    LOG_E
} LogLevel;

#define PRFX_DEBUG @"<DEBUG>"
#define PRFX_INFO @"<INFO>"
#define PRFX_WARN @"<WARN>"
#define PRFX_ERROR @"<ERROR>"

void Log(LogLevel level, NSString* fmt, ...);
// Exfil: like Log, and also kept for the reports people can send. Only the streaming code uses
// it: elsewhere the log has pairing PINs, PC names and request URLs, which must never be in one.
void LogForReport(LogLevel level, NSString* fmt, ...);
// The same for the streaming library, which logs parts of lines
void ExfilReportNote(const char* text);
// The kept lines, oldest first, with addresses and keys taken out
NSArray<NSString*>* ExfilReportLines(void);
NSString* ExfilReportRedact(NSString* text);
void LogTag(LogLevel level, NSString* tag, NSString* fmt, ...);

#endif
