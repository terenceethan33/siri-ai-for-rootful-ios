#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <spawn.h>
#import <sys/sysctl.h>
#import <signal.h>
#import <unistd.h>

extern char **environ;

@interface PSSpecifier (SiriAIPrivate)
- (void)setValues:(NSArray *)values titles:(NSArray *)titles;
@end

static NSString *const kPrefsDomain = @"com.terenceethan33.siriai";
static NSString *const kModelsDir = @"/var/mobile/Library/Application Support/SiriAI/models";
static NSString *const kLlamaServerBin = @"/usr/bin/siriai-llama-server";
static NSString *const kServerPIDFile = @"/tmp/siriai-llama-server.pid";

static NSDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *SiriAILocalModelMap(void) {
    return @{
        @"smollm2-135m-q4": @{
            @"filename": @"SmolLM2-135M-Instruct-Q4_K_M.gguf",
            @"url": @"https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF/resolve/main/SmolLM2-135M-Instruct-Q4_K_M.gguf"
        },
        @"smollm2-135m-q8": @{
            @"filename": @"SmolLM2-135M-Instruct-Q8_0.gguf",
            @"url": @"https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF/resolve/main/SmolLM2-135M-Instruct-Q8_0.gguf"
        },
        @"smollm2-360m-q2": @{
            @"filename": @"SmolLM2-360M-Instruct-Q2_K.gguf",
            @"url": @"https://huggingface.co/bartowski/SmolLM2-360M-Instruct-GGUF/resolve/main/SmolLM2-360M-Instruct-Q2_K.gguf"
        },
        @"gemma-3-270m-q2": @{
            @"filename": @"gemma-3-270m-it-Q2_K.gguf",
            @"url": @"https://huggingface.co/unsloth/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-Q2_K.gguf"
        },
        @"gemma-3-270m-iq4xs": @{
            @"filename": @"gemma-3-270m-it-IQ4_XS.gguf",
            @"url": @"https://huggingface.co/unsloth/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-IQ4_XS.gguf"
        },
        @"gemma-3-270m-q3": @{
            @"filename": @"gemma-3-270m-it-Q3_K_M.gguf",
            @"url": @"https://huggingface.co/unsloth/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-Q3_K_M.gguf"
        },
        @"gemma-3-270m-q4": @{
            @"filename": @"gemma-3-270m-it-Q4_K_M.gguf",
            @"url": @"https://huggingface.co/second-state/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-Q4_K_M.gguf"
        },
        @"smollm2-360m-q4": @{
            @"filename": @"SmolLM2-360M-Instruct-Q4_K_M.gguf",
            @"url": @"https://huggingface.co/bartowski/SmolLM2-360M-Instruct-GGUF/resolve/main/SmolLM2-360M-Instruct-Q4_K_M.gguf"
        },
        @"gemma-3-270m-q8": @{
            @"filename": @"gemma-3-270m-it-Q8_0.gguf",
            @"url": @"https://huggingface.co/second-state/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-Q8_0.gguf"
        },
        @"qwen2.5-0.5b-q4": @{
            @"filename": @"qwen2.5-0.5b-instruct-q4_k_m.gguf",
            @"url": @"https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_k_m.gguf"
        },
        @"gemma-3-1b-q4": @{
            @"filename": @"gemma-3-1b-it-Q4_K_M.gguf",
            @"url": @"https://huggingface.co/lmstudio-community/gemma-3-1b-it-GGUF/resolve/main/gemma-3-1b-it-Q4_K_M.gguf"
        },
        @"gemma-3-1b-q8": @{
            @"filename": @"google_gemma-3-1b-it-Q8_0.gguf",
            @"url": @"https://huggingface.co/bartowski/google_gemma-3-1b-it-GGUF/resolve/main/google_gemma-3-1b-it-Q8_0.gguf"
        },
        @"gemma-2-2b-iq3": @{
            @"filename": @"gemma-2-2b-it-IQ3_M.gguf",
            @"url": @"https://huggingface.co/bartowski/gemma-2-2b-it-GGUF/resolve/main/gemma-2-2b-it-IQ3_M.gguf"
        },
        @"gemma-2-2b-q4": @{
            @"filename": @"gemma-2-2b-it-Q4_K_M.gguf",
            @"url": @"https://huggingface.co/bartowski/gemma-2-2b-it-GGUF/resolve/main/gemma-2-2b-it-Q4_K_M.gguf"
        },
        @"gemma-2-2b-q5": @{
            @"filename": @"gemma-2-2b-it-Q5_K_M.gguf",
            @"url": @"https://huggingface.co/bartowski/gemma-2-2b-it-GGUF/resolve/main/gemma-2-2b-it-Q5_K_M.gguf"
        }
    };
}

static NSString *SiriAIDeviceMachine(void) {
    size_t size = 0;
    sysctlbyname("hw.machine", NULL, &size, NULL, 0);
    if (size == 0) return @"";
    char *machine = malloc(size);
    if (!machine) return @"";
    sysctlbyname("hw.machine", machine, &size, NULL, 0);
    NSString *result = [NSString stringWithUTF8String:machine];
    free(machine);
    return result ?: @"";
}

static int SiriAIIPhoneMajor(void) {
    NSString *machine = SiriAIDeviceMachine();
    if (![machine hasPrefix:@"iPhone"]) return 0;
    NSString *rest = [machine substringFromIndex:6];
    NSArray<NSString *> *parts = [rest componentsSeparatedByString:@","];
    return parts.count > 0 ? parts[0].intValue : 0;
}

static BOOL SiriAIIsA10OrNewer(void) {
    NSString *machine = SiriAIDeviceMachine();
    if ([machine hasPrefix:@"iPhone"]) {
        return SiriAIIPhoneMajor() >= 9; // iPhone9,x (A10) and newer
    }
    return YES;
}

static BOOL SiriAIIsA10(void) {
    NSString *machine = SiriAIDeviceMachine();
    return [machine hasPrefix:@"iPhone9,"];
}

@interface SiriAIRootListController : PSListController <NSURLSessionDownloadDelegate>
@property (nonatomic, strong) NSMutableDictionary<NSString *, PSSpecifier *> *cachedSpecifiers;
@property (nonatomic, strong) NSURLSession *downloadSession;
@property (nonatomic, strong) NSString *activeDownloadFilename;
@property (nonatomic, strong) UIAlertController *progressAlert;
@end

@implementation SiriAIRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
        self.cachedSpecifiers = [NSMutableDictionary dictionary];
        for (PSSpecifier *spec in _specifiers) {
            NSString *specID = [spec propertyForKey:@"id"];
            if (specID.length > 0) {
                self.cachedSpecifiers[specID] = spec;
            }
        }
        [self populateVoiceSpecifier];
        if (!SiriAIIsA10OrNewer()) {
            PSSpecifier *localToggle = self.cachedSpecifiers[@"UseLocalAI"];
            if (localToggle) {
                [localToggle setProperty:@NO forKey:@"enabled"];
                [localToggle setProperty:@"Local AI (Requires A10+)" forKey:@"label"];
            }
        }
        [self updateDynamicVisibilityAnimated:NO];
    }
    return _specifiers;
}

- (void)populateVoiceSpecifier {
    PSSpecifier *voiceSpec = self.cachedSpecifiers[@"SelectedVoice"];
    if (!voiceSpec) return;

    NSMutableArray *values = [NSMutableArray arrayWithObjects:@"default", @"preset_bright", @"preset_deep", @"preset_fast", nil];
    NSMutableArray *titles = [NSMutableArray arrayWithObjects:@"Default", @"Voice 1 (Bright)", @"Voice 2 (Deep)", @"Voice 3 (Fast)", nil];

    NSArray<AVSpeechSynthesisVoice *> *voices = [AVSpeechSynthesisVoice speechVoices];
    for (AVSpeechSynthesisVoice *v in voices) {
        if ([v.language hasPrefix:@"en"] && v.identifier.length > 0) {
            [values addObject:v.identifier];
            NSString *qualityTag = (v.quality == AVSpeechSynthesisVoiceQualityEnhanced) ? @" (Enhanced)" : @"";
            NSString *voiceName = v.name ?: v.identifier;
            [titles addObject:[NSString stringWithFormat:@"%@ [%@]%@", voiceName, v.language, qualityTag]];
        }
    }
    [voiceSpec setValues:values titles:titles];
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsDomain);
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)[specifier propertyForKey:@"key"],
                                                        (__bridge CFStringRef)kPrefsDomain);
    if (value) {
        return (__bridge_transfer id)value;
    }
    return [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (key.length > 0) {
        CFPreferencesSetAppValue((__bridge CFStringRef)key,
                                 (__bridge CFPropertyListRef)value,
                                 (__bridge CFStringRef)kPrefsDomain);
        CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsDomain);
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFSTR("com.terenceethan33.siriai/prefsChanged"),
                                             NULL, NULL, true);
    }
    if ([key isEqualToString:@"apiProvider"]) {
        [self updateDynamicVisibilityAnimated:YES];
    }
}

- (void)updateDynamicVisibilityAnimated:(BOOL)animated {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsDomain);
    NSNumber *providerNum = (__bridge_transfer NSNumber *)CFPreferencesCopyAppValue(CFSTR("apiProvider"),
                                                                                    (__bridge CFStringRef)kPrefsDomain);
    NSInteger provider = providerNum ? providerNum.integerValue : 0;

    NSArray<NSString *> *geminiIDs = @[@"GeminiAPIKey", @"GeminiModel", @"GeminiThinking"];
    NSArray<NSString *> *chatgptIDs = @[@"OpenAIAPIKey", @"ChatGPTModel"];

    PSSpecifier *anchor = self.cachedSpecifiers[@"APIProvider"];
    if (!anchor) return;

    NSMutableArray *toRemove = [NSMutableArray array];
    NSMutableArray *toInsert = [NSMutableArray array];

    NSArray<NSString *> *showIDs = (provider == 1) ? chatgptIDs : geminiIDs;
    NSArray<NSString *> *hideIDs = (provider == 1) ? geminiIDs : chatgptIDs;

    for (NSString *specID in hideIDs) {
        PSSpecifier *spec = self.cachedSpecifiers[specID];
        if (spec && [_specifiers containsObject:spec]) {
            [toRemove addObject:spec];
        }
    }
    for (NSString *specID in showIDs) {
        PSSpecifier *spec = self.cachedSpecifiers[specID];
        if (spec && ![_specifiers containsObject:spec]) {
            [toInsert addObject:spec];
        }
    }

    if (toRemove.count > 0) {
        [self removeContiguousSpecifiers:toRemove animated:animated];
    }
    if (toInsert.count > 0) {
        [self insertContiguousSpecifiers:toInsert afterSpecifier:anchor animated:animated];
    }
}

- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    });
}

- (NSString *)selectedLocalModelKey {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsDomain);
    NSString *key = (__bridge_transfer NSString *)CFPreferencesCopyAppValue(CFSTR("localModel"),
                                                                            (__bridge CFStringRef)kPrefsDomain);
    return key.length > 0 ? key : @"gemma-3-270m-q4";
}

- (void)downloadSelectedLocalModel {
    if (!SiriAIIsA10OrNewer()) {
        [self showAlertWithTitle:@"Not Supported" message:@"Local AI requires an A10 device (iPhone 7) or newer."];
        return;
    }

    NSString *key = [self selectedLocalModelKey];
    NSDictionary *info = SiriAILocalModelMap()[key];
    if (!info) {
        [self showAlertWithTitle:@"Model Error" message:@"Selected model was not found in the library."];
        return;
    }

    NSString *filename = info[@"filename"];
    NSString *urlString = info[@"url"];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:kModelsDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *destPath = [kModelsDir stringByAppendingPathComponent:filename];

    if ([fm fileExistsAtPath:destPath]) {
        [self showAlertWithTitle:@"Already Downloaded" message:[NSString stringWithFormat:@"%@ is already saved in:\n%@", filename, kModelsDir]];
        return;
    }

    self.activeDownloadFilename = filename;
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration defaultSessionConfiguration];
    self.downloadSession = [NSURLSession sessionWithConfiguration:config delegate:self delegateQueue:[NSOperationQueue mainQueue]];
    NSURL *url = [NSURL URLWithString:urlString];
    NSURLSessionDownloadTask *task = [self.downloadSession downloadTaskWithURL:url];

    self.progressAlert = [UIAlertController alertControllerWithTitle:@"Downloading Model"
                                                             message:[NSString stringWithFormat:@"%@\n0%%", filename]
                                                      preferredStyle:UIAlertControllerStyleAlert];
    [self.progressAlert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        [task cancel];
    }]];
    [self presentViewController:self.progressAlert animated:YES completion:nil];
    [task resume];
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask didWriteData:(int64_t)bytesWritten totalBytesWritten:(int64_t)totalBytesWritten totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    if (totalBytesExpectedToWrite > 0 && self.progressAlert) {
        double pct = (double)totalBytesWritten / (double)totalBytesExpectedToWrite * 100.0;
        self.progressAlert.message = [NSString stringWithFormat:@"%@\n%.1f%%", self.activeDownloadFilename ?: @"Model", pct];
    }
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask didFinishDownloadingToURL:(NSURL *)location {
    NSString *destPath = [kModelsDir stringByAppendingPathComponent:self.activeDownloadFilename];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:destPath error:nil];
    NSError *err = nil;
    [fm moveItemAtURL:location toURL:[NSURL fileURLWithPath:destPath] error:&err];

    if (self.progressAlert) {
        [self.progressAlert dismissViewControllerAnimated:YES completion:^{
            self.progressAlert = nil;
            if (err) {
                [self showAlertWithTitle:@"Save Failed" message:err.localizedDescription];
            } else {
                [self showAlertWithTitle:@"Download Complete" message:[NSString stringWithFormat:@"Saved %@.\nTap Start Local Server to run it.", self.activeDownloadFilename]];
            }
        }];
    }
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (error && error.code != NSURLErrorCancelled) {
        if (self.progressAlert) {
            [self.progressAlert dismissViewControllerAnimated:YES completion:^{
                self.progressAlert = nil;
                [self showAlertWithTitle:@"Download Failed" message:error.localizedDescription];
            }];
        }
    }
}

- (void)startLocalServer {
    if (!SiriAIIsA10OrNewer()) {
        [self showAlertWithTitle:@"Not Supported" message:@"Local AI requires A10 (iPhone 7) or newer."];
        return;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm isExecutableFileAtPath:kLlamaServerBin]) {
        [self showAlertWithTitle:@"Server Binary Missing" message:@"Could not find executable /usr/bin/siriai-llama-server."];
        return;
    }

    NSString *key = [self selectedLocalModelKey];
    NSDictionary *info = SiriAILocalModelMap()[key];
    NSString *modelPath = [kModelsDir stringByAppendingPathComponent:info[@"filename"] ?: @""];
    if (![fm fileExistsAtPath:modelPath]) {
        [self showAlertWithTitle:@"Model Not Found" message:@"Tap Download Selected Model first (or copy your .gguf file into /var/mobile/Library/Application Support/SiriAI/models/)."];
        return;
    }

    [self stopLocalServerSilently];

    BOOL isA10 = SiriAIIsA10();
    const char *ctxSize = isA10 ? "512" : "1024";
    const char *threads = isA10 ? "2" : "4";

    pid_t pid = 0;
    const char *args[] = {
        kLlamaServerBin.UTF8String,
        "-m", modelPath.UTF8String,
        "--host", "127.0.0.1",
        "--port", "8080",
        "-c", ctxSize,
        "-t", threads,
        NULL
    };

    int status = posix_spawn(&pid, kLlamaServerBin.UTF8String, NULL, NULL, (char *const *)args, environ);
    if (status == 0 && pid > 0) {
        NSString *pidStr = [NSString stringWithFormat:@"%d", pid];
        [pidStr writeToFile:kServerPIDFile atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [self showAlertWithTitle:@"Local Server Started"
                         message:[NSString stringWithFormat:@"Model: %@\nMode: %@\nURL: http://127.0.0.1:8080", info[@"filename"], isA10 ? @"A10 Low-RAM (-c 512 -t 2)" : @"Standard (-c 1024 -t 4)"]];
    } else {
        [self showAlertWithTitle:@"Launch Failed" message:[NSString stringWithFormat:@"posix_spawn returned %d", status]];
    }
}

- (void)stopLocalServerSilently {
    NSString *pidStr = [NSString stringWithContentsOfFile:kServerPIDFile encoding:NSUTF8StringEncoding error:nil];
    pid_t pid = (pid_t)pidStr.intValue;
    if (pid > 0) {
        kill(pid, SIGTERM);
    }
    [[NSFileManager defaultManager] removeItemAtPath:kServerPIDFile error:nil];
}

- (void)stopLocalServer {
    [self stopLocalServerSilently];
    [self showAlertWithTitle:@"Local Server Stopped" message:@"siriai-llama-server has been stopped."];
}

- (void)respringDevice {
    pid_t pid;
    const char *args[] = {"killall", "-9", "backboardd", NULL};
    posix_spawn(&pid, "/usr/bin/killall", NULL, NULL, (char *const *)args, environ);
}

@end
