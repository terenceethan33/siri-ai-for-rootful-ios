#import "SiriAIRootListController.h"
#import <Preferences/PSSpecifier.h>
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <sys/utsname.h>
#import <spawn.h>

#define kModelsDir @"/var/mobile/Library/Application Support/SiriAI/models"
#define kLlamaServerBin "/usr/bin/siriai-llama-server"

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
    NSString *_currentProvider;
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

- (void)showAlert:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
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
        ? [NSString stringWithFormat:@"A11 Neural Engine detected (%@). Place your .gguf file in:\n%@", machine, kModelsDir]
        : [NSString stringWithFormat:@"Requires A11 iPhone (iPhone 8 / 8 Plus / X). Detected: %@ (A10 tuning in 2.0~beta4).", machine];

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
        if (!_currentProvider) {
            CFPreferencesAppSynchronize(CFSTR("com.terenceethan33.siriai"));
            NSUserDefaults *prefs = [[NSUserDefaults alloc] initWithSuiteName:@"com.terenceethan33.siriai"];
            _currentProvider = [prefs stringForKey:@"provider"] ?: @"gemini";
        }
        BOOL isChatGPT = [_currentProvider isEqualToString:@"chatgpt"];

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
        _currentProvider = [value isKindOfClass:[NSString class]] ? value : @"gemini";
        [self reloadSpecifiers];
    }
}

- (void)openHuggingFaceLocalModel {
    CFPreferencesAppSynchronize(CFSTR("com.terenceethan33.siriai"));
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

- (void)startLlamaServer {
    NSString *machine = [self deviceHardwareModel];
    if (![self isA11Hardware:machine]) {
        [self showAlert:@"Local AI (beta)"
                message:[NSString stringWithFormat:@"Requires A11 iPhone (iPhone 8 / 8 Plus / X). Detected: %@.\n\nA10 tuning is coming in 2.0~beta4.", machine]];
        return;
    }

    CFPreferencesAppSynchronize(CFSTR("com.terenceethan33.siriai"));
    NSUserDefaults *prefs = [[NSUserDefaults alloc] initWithSuiteName:@"com.terenceethan33.siriai"];
    NSString *modelFile = [prefs stringForKey:@"localModel"] ?: @"gemma-3-1b-it-Q4_K_M.gguf";
    NSString *modelPath = [kModelsDir stringByAppendingPathComponent:modelFile];

    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:kModelsDir withIntermediateDirectories:YES attributes:nil error:nil];

    if (![fm fileExistsAtPath:modelPath]) {
        [self showAlert:@"Model Not Found"
                message:[NSString stringWithFormat:@"Download %@ from Hugging Face and place it in:\n%@", modelFile, kModelsDir]];
        return;
    }

    if (![fm fileExistsAtPath:@kLlamaServerBin]) {
        [self showAlert:@"Engine Missing"
                message:@"siriai-llama-server was not found at /usr/bin/siriai-llama-server."];
        return;
    }

    pid_t pid;
    const char *args[] = {
        kLlamaServerBin,
        "-m", [modelPath UTF8String],
        "--host", "127.0.0.1",
        "--port", "8080",
        "-c", "1024",
        NULL
    };
    int status = posix_spawn(&pid, kLlamaServerBin, NULL, NULL, (char *const *)args, NULL);
    if (status == 0) {
        [self showAlert:@"llama.cpp Started"
                message:[NSString stringWithFormat:@"Loading %@ on 127.0.0.1:8080.", modelFile]];
    } else {
        [self showAlert:@"Start Failed"
                message:[NSString stringWithFormat:@"posix_spawn returned error code %d.", status]];
    }
}

- (void)stopLlamaServer {
    pid_t pid;
    const char *args[] = {"killall", "-9", "siriai-llama-server", NULL};
    posix_spawn(&pid, "/usr/bin/killall", NULL, NULL, (char *const *)args, NULL);
    [self showAlert:@"llama.cpp Stopped" message:@"Local AI server stopped and memory freed."];
}

- (void)respring {
    pid_t pid;
    const char *args[] = {"killall", "-9", "SpringBoard", "assistantd", NULL};
    posix_spawn(&pid, "/usr/bin/killall", NULL, NULL, (char *const *)args, NULL);
}

@end
