#import "SiriAIRootListController.h"
#import <Preferences/PSSpecifier.h>
#import <AVFoundation/AVFoundation.h>
#import <sys/utsname.h>
#import <spawn.h>

@interface PSSpecifier (SiriAI)
- (void)setValues:(NSArray *)values titles:(NSArray *)titles;
- (id)propertyForKey:(NSString *)key;
- (void)setProperty:(id)property forKey:(NSString *)key;
@end

@implementation SiriAIRootListController

- (NSString *)deviceHardwareModel {
    struct utsname systemInfo;
    uname(&systemInfo);
    return [NSString stringWithCString:systemInfo.machine encoding:NSUTF8StringEncoding];
}

- (BOOL)isA11Hardware:(NSString *)machine {
    NSSet *a11Models = [NSSet setWithObjects:
        @"iPhone10,1", @"iPhone10,4",
        @"iPhone10,2", @"iPhone10,5",
        @"iPhone10,3", @"iPhone10,6",
        nil];
    return [a11Models containsObject:machine];
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *specs = [[self loadSpecifiersFromPlistName:@"Root" target:self] mutableCopy];

        NSMutableArray *voiceTitles = [NSMutableArray arrayWithObjects:
            @"Default",
            @"Voice 1 (Bright)",
            @"Voice 2 (Deep)",
            @"Voice 3 (Fast)",
            nil];
        NSMutableArray *voiceValues = [NSMutableArray arrayWithObjects:
            @"",
            @"preset:voice1",
            @"preset:voice2",
            @"preset:voice3",
            nil];

        NSArray<AVSpeechSynthesisVoice *> *voices = [AVSpeechSynthesisVoice speechVoices];
        NSArray<AVSpeechSynthesisVoice *> *sorted = [voices sortedArrayUsingComparator:^NSComparisonResult(AVSpeechSynthesisVoice *a, AVSpeechSynthesisVoice *b) {
            BOOL aSiri = [a.identifier.lowercaseString containsString:@"siri"] || a.quality >= AVSpeechSynthesisVoiceQualityEnhanced;
            BOOL bSiri = [b.identifier.lowercaseString containsString:@"siri"] || b.quality >= AVSpeechSynthesisVoiceQualityEnhanced;
            if (aSiri != bSiri) return aSiri ? NSOrderedAscending : NSOrderedDescending;
            return [a.name localizedCaseInsensitiveCompare:b.name];
        }];

        for (AVSpeechSynthesisVoice *v in sorted) {
            if (!v.identifier || v.identifier.length == 0) continue;
            BOOL isSiri = [v.identifier.lowercaseString containsString:@"siri"];
            NSString *prefix = isSiri ? @"Siri - " : @"";
            NSString *title = [NSString stringWithFormat:@"%@%@ (%@)", prefix, v.name ?: @"Voice", v.language ?: @""];
            [voiceTitles addObject:title];
            [voiceValues addObject:v.identifier];
        }

        NSString *machine = [self deviceHardwareModel];
        BOOL a11 = [self isA11Hardware:machine];
        NSString *localFooter = a11
            ? [NSString stringWithFormat:@"A11 Neural Engine detected (%@). Connects to local server at 127.0.0.1:8080/v1/chat/completions.", machine]
            : [NSString stringWithFormat:@"Requires A11 iPhone (iPhone 8 / 8 Plus / X) for Neural Engine. Detected: %@ (A10 support coming soon).", machine];

        for (PSSpecifier *spec in specs) {
            NSString *key = [spec propertyForKey:@"key"];
            if ([key isEqualToString:@"voiceId"]) {
                [spec setValues:voiceValues titles:voiceTitles];
            }
            NSString *specId = [spec propertyForKey:@"id"];
            if ([specId isEqualToString:@"LocalAIGroup"]) {
                [spec setProperty:localFooter forKey:@"footerText"];
            }
        }

        _specifiers = specs;
    }
    return _specifiers;
}

- (void)respring {
    pid_t pid;
    const char *args[] = {"killall", "-9", "SpringBoard", "assistantd", NULL};
    posix_spawn(&pid, "/usr/bin/killall", NULL, NULL, (char *const *)args, NULL);
}

@end
