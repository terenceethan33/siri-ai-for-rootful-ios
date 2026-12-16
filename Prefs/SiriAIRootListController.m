#import "SiriAIRootListController.h"
#import <Preferences/PSSpecifier.h>
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <sys/utsname.h>
#import <spawn.h>

@interface PSSpecifier (SiriAI)
- (void)setValues:(NSArray *)values titles:(NSArray *)titles;
- (id)propertyForKey:(NSString *)key;
- (void)setProperty:(id)property forKey:(NSString *)key;
@end

@interface PSListController (SiriAI)
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier;
@end

@implementation SiriAIRootListController {
    NSArray *_allSpecifiers;
}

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

- (NSArray *)buildAllSpecifiers {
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
        ? [NSString stringWithFormat:@"A11 Neural Engine detected (%@). Text-only Gemma GGUF models from Hugging Face (PocketPal AI compatible).", machine]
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

    return specs;
}

- (NSArray *)specifiers {
    if (!_allSpecifiers) {
        _allSpecifiers = [self buildAllSpecifiers];
    }
    if (!_specifiers) {
        NSUserDefaults *prefs = [[NSUserDefaults alloc] initWithSuiteName:@"com.terenceethan33.siriai"];
        NSString *provider = [prefs stringForKey:@"provider"] ?: @"gemini";
        BOOL isChatGPT = [provider isEqualToString:@"chatgpt"];

        NSSet *geminiOnlyIds = [NSSet setWithObjects:@"GeminiAPIKey", @"GeminiModel", @"GeminiThinking", nil];
        NSSet *chatgptOnlyIds = [NSSet setWithObjects:@"OpenAIAPIKey", @"ChatGPTModel", nil];

        NSMutableArray *filtered = [NSMutableArray array];
        for (PSSpecifier *spec in _allSpecifiers) {
            NSString *specId = [spec propertyForKey:@"id"];
            if (isChatGPT && [geminiOnlyIds containsObject:specId]) continue;
            if (!isChatGPT && [chatgptOnlyIds containsObject:specId]) continue;

            if ([specId isEqualToString:@"EnterAPIGroup"]) {
                NSString *footer = isChatGPT
                    ? @"All ChatGPT models require your own paid OpenAI API key."
                    : @"Models below 3.0 are blocked. Off falls back to Low on Gemini 4.";
                [spec setProperty:footer forKey:@"footerText"];
            }
            [filtered addObject:spec];
        }
        _specifiers = filtered;
    }
    return _specifiers;
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    [super setPreferenceValue:value specifier:specifier];
    NSString *key = [specifier propertyForKey:@"key"];
    if ([key isEqualToString:@"provider"]) {
        [self reloadSpecifiers];
    }
}

- (void)openHuggingFaceLocalModel {
    NSUserDefaults *prefs = [[NSUserDefaults alloc] initWithSuiteName:@"com.terenceethan33.siriai"];
    NSString *selected = [prefs stringForKey:@"localModel"] ?: @"gemma-3-1b-it-Q4_K_M.gguf";

    NSString *urlString = @"https://huggingface.co/lmstudio-community/gemma-3-1b-it-GGUF";
    if ([selected containsString:@"gemma-3-1b-it-Q8_0"]) {
        urlString = @"https://huggingface.co/bartowski/google_gemma-3-1b-it-GGUF";
    } else if ([selected containsString:@"gemma-2-2b-it"]) {
        urlString = @"https://huggingface.co/bartowski/gemma-2-2b-it-GGUF";
    }

    NSURL *url = [NSURL URLWithString:urlString];
    if (url) {
        [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
    }
}

- (void)respring {
    pid_t pid;
    const char *args[] = {"killall", "-9", "SpringBoard", "assistantd", NULL};
    posix_spawn(&pid, "/usr/bin/killall", NULL, NULL, (char *const *)args, NULL);
}

@end
