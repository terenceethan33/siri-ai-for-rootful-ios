#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <spawn.h>
#import <sys/sysctl.h>
#import <sys/wait.h>
#import <signal.h>
#import <unistd.h>
#import <fcntl.h>

extern char **environ;

@interface PSSpecifier (SiriAIPrivate)
- (void)setValues:(NSArray *)values titles:(NSArray *)titles;
@end

static NSString *const kPrefsDomain = @"com.terenceethan33.siriai";
static NSString *const kModelsDir = @"/var/mobile/Library/Application Support/SiriAI/models";
static NSString *const kLlamaServerBin = @"/usr/bin/siriai-llama-server";
static NSString *const kWhisperBin = @"/usr/bin/siriai-whisper-cli";
static NSString *const kWhisperModelFile = @"ggml-tiny.en-q5_1.bin";
static NSString *const kWhisperModelURL = @"https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.en-q5_1.bin";
static NSString *const kServerPIDFile = @"/tmp/siriai-llama-server.pid";
static NSString *const kVoiceWAVPath = @"/tmp/siriai-voice.wav";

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
        return SiriAIIPhoneMajor() >= 9;
    }
    return YES;
}

static BOOL SiriAIIsA10(void) {
    return [SiriAIDeviceMachine() hasPrefix:@"iPhone9,"];
}

@interface SiriAIRootListController : PSListController <NSURLSessionDownloadDelegate, AVSpeechSynthesizerDelegate>
@property (nonatomic, strong) NSMutableDictionary<NSString *, PSSpecifier *> *cachedSpecifiers;
@property (nonatomic, strong) NSURLSession *downloadSession;
@property (nonatomic, strong) NSString *activeDownloadFilename;
@property (nonatomic, strong) UIAlertController *progressAlert;
@property (nonatomic, strong) AVAudioRecorder *audioRecorder;
@property (nonatomic, strong) AVSpeechSynthesizer *offlineSynthesizer;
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
    NSString *key = [specifier propertyForKey:@"key"];
    if (key.length == 0) return [specifier propertyForKey:@"default"];
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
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
    id rawProvider = (__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("apiProvider"),
                                                                     (__bridge CFStringRef)kPrefsDomain);
    NSInteger provider = [rawProvider isKindOfClass:[NSNumber class]] ? [(NSNumber *)rawProvider integerValue] : 0;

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
    id raw = (__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("localModel"),
                                                             (__bridge CFStringRef)kPrefsDomain);
    if ([raw isKindOfClass:[NSString class]] && ((NSString *)raw).length > 0) {
        return (NSString *)raw;
    }
    return @"smollm2-135m-q4";
}

- (NSString *)localServerURLString {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsDomain);
    id raw = (__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("localServerURL"),
                                                             (__bridge CFStringRef)kPrefsDomain);
    if ([raw isKindOfClass:[NSString class]] && ((NSString *)raw).length > 0) {
        return (NSString *)raw;
    }
    return @"http://127.0.0.1:8080/v1/chat/completions";
}

- (void)startDownloadFromURL:(NSString *)urlString filename:(NSString *)filename {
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

    self.progressAlert = [UIAlertController alertControllerWithTitle:@"Downloading"
                                                             message:[NSString stringWithFormat:@"%@\n0%%", filename]
                                                      preferredStyle:UIAlertControllerStyleAlert];
    [self.progressAlert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        [task cancel];
    }]];
    [self presentViewController:self.progressAlert animated:YES completion:nil];
    [task resume];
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

    [self startDownloadFromURL:info[@"url"] filename:info[@"filename"]];
}

- (void)downloadWhisperModel {
    if (!SiriAIIsA10OrNewer()) {
        [self showAlertWithTitle:@"Not Supported" message:@"Offline voice requires an A10 device (iPhone 7) or newer."];
        return;
    }
    [self startDownloadFromURL:kWhisperModelURL filename:kWhisperModelFile];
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
                [self showAlertWithTitle:@"Download Complete" message:[NSString stringWithFormat:@"Saved %@.", self.activeDownloadFilename]];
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
        [self showAlertWithTitle:@"Model Not Found" message:@"Tap Download Selected Model first."];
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
                         message:[NSString stringWithFormat:@"Model: %@\nMode: %@\nWait 15–30s, then tap Open Offline SiriAI.", info[@"filename"], isA10 ? @"A10 Low-RAM (-c 512 -t 2)" : @"Standard (-c 1024 -t 4)"]];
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

- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didFinishSpeechUtterance:(AVSpeechUtterance *)utterance {
    [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
}

- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didCancelSpeechUtterance:(AVSpeechUtterance *)utterance {
    [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
}

- (void)speakOfflineReply:(NSString *)text {
    if (text.length == 0) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        AVAudioSession *session = [AVAudioSession sharedInstance];
        [session setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionDuckOthers error:nil];
        [session setActive:YES error:nil];

        if (!self.offlineSynthesizer) {
            self.offlineSynthesizer = [[AVSpeechSynthesizer alloc] init];
            self.offlineSynthesizer.delegate = self;
        }
        if (self.offlineSynthesizer.isSpeaking) {
            [self.offlineSynthesizer stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
        }
        AVSpeechUtterance *u = [AVSpeechUtterance speechUtteranceWithString:text];
        u.rate = 0.50f;
        for (AVSpeechSynthesisVoice *v in [AVSpeechSynthesisVoice speechVoices]) {
            if ([v.language hasPrefix:@"en"] && v.quality == AVSpeechSynthesisVoiceQualityEnhanced) {
                u.voice = v;
                break;
            }
        }
        if (!u.voice) {
            u.voice = [AVSpeechSynthesisVoice voiceWithLanguage:@"en-US"];
        }
        [self.offlineSynthesizer speakUtterance:u];
    });
}

- (void)sendOfflinePrompt:(NSString *)prompt {
    NSString *trimmed = [prompt stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return;

    NSURL *url = [NSURL URLWithString:[self localServerURLString]];
    if (!url) {
        [self showAlertWithTitle:@"Invalid URL" message:@"Check Local URL in SiriAI Settings."];
        return;
    }

    UIAlertController *thinking = [UIAlertController alertControllerWithTitle:@"Local AI" message:@"Generating offline reply..." preferredStyle:UIAlertControllerStyleAlert];
    [self presentViewController:thinking animated:YES completion:nil];

    NSDictionary *body = @{
        @"model": [self selectedLocalModelKey],
        @"messages": @[
            @{@"role": @"user", @"content": trimmed}
        ],
        @"max_tokens": @180,
        @"temperature": @0.7,
        @"stream": @NO
    };

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 90.0;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
    cfg.timeoutIntervalForRequest = 90.0;
    cfg.timeoutIntervalForResource = 90.0;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:cfg];

    [[session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [thinking dismissViewControllerAnimated:YES completion:^{
                if (error) {
                    [self showAlertWithTitle:@"Local AI Error" message:[NSString stringWithFormat:@"%@\nMake sure you tapped Start Local Server first.", error.localizedDescription]];
                    return;
                }

                NSInteger statusCode = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
                NSString *rawText = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
                NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;

                NSString *reply = nil;
                if ([json isKindOfClass:[NSDictionary class]]) {
                    NSArray *choices = json[@"choices"];
                    if ([choices isKindOfClass:[NSArray class]] && choices.count > 0) {
                        id msg = choices[0][@"message"];
                        if ([msg isKindOfClass:[NSDictionary class]]) {
                            id content = msg[@"content"];
                            if ([content isKindOfClass:[NSString class]] && ((NSString *)content).length > 0) {
                                reply = content;
                            } else {
                                id reasoning = msg[@"reasoning_content"];
                                if ([reasoning isKindOfClass:[NSString class]] && ((NSString *)reasoning).length > 0) {
                                    reply = reasoning;
                                }
                            }
                        }
                        if (reply.length == 0) {
                            id altText = choices[0][@"text"];
                            if ([altText isKindOfClass:[NSString class]] && ((NSString *)altText).length > 0) {
                                reply = altText;
                            }
                        }
                    }
                    if (reply.length == 0 && [json[@"error"] isKindOfClass:[NSDictionary class]]) {
                        id errMsg = json[@"error"][@"message"];
                        if ([errMsg isKindOfClass:[NSString class]]) {
                            reply = [NSString stringWithFormat:@"Server (HTTP %ld): %@", (long)statusCode, errMsg];
                        }
                    }
                }

                if (reply.length == 0) {
                    NSString *snippet = rawText.length > 220 ? [rawText substringToIndex:220] : rawText;
                    reply = [NSString stringWithFormat:@"Empty reply (HTTP %ld): %@", (long)statusCode, snippet.length > 0 ? snippet : @"<empty body>"];
                }

                reply = [reply stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (statusCode == 200) {
                    [self speakOfflineReply:reply];
                }

                UIAlertController *resAlert = [UIAlertController alertControllerWithTitle:@"SiriAI (Offline)" message:reply preferredStyle:UIAlertControllerStyleAlert];
                [resAlert addAction:[UIAlertAction actionWithTitle:@"Ask Again" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                    [self openOfflineChat];
                }]];
                [resAlert addAction:[UIAlertAction actionWithTitle:@"Done" style:UIAlertActionStyleCancel handler:nil]];
                [self presentViewController:resAlert animated:YES completion:nil];
            }];
        });
    }] resume];
}

- (void)startOfflineVoiceCapture {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *whisperModelPath = [kModelsDir stringByAppendingPathComponent:kWhisperModelFile];

    if (![fm isExecutableFileAtPath:kWhisperBin]) {
        [self showAlertWithTitle:@"Offline Voice Binary Missing"
                         message:@"/usr/bin/siriai-whisper-cli is not installed yet. Use Send Text offline for now."];
        return;
    }
    if (![fm fileExistsAtPath:whisperModelPath]) {
        [self showAlertWithTitle:@"Voice Model Missing"
                         message:@"Tap Download Offline Voice Model (32 MB) first."];
        return;
    }

    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session requestRecordPermission:^(BOOL granted) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!granted) {
                [self showAlertWithTitle:@"Microphone Denied" message:@"Allow Microphone access for Settings in iOS Privacy settings."];
                return;
            }
            [session setCategory:AVAudioSessionCategoryPlayAndRecord error:nil];
            [session setActive:YES error:nil];

            NSDictionary *settings = @{
                AVFormatIDKey: @(kAudioFormatLinearPCM),
                AVSampleRateKey: @16000.0,
                AVNumberOfChannelsKey: @1,
                AVLinearPCMBitDepthKey: @16,
                AVLinearPCMIsFloatKey: @NO,
                AVLinearPCMIsBigEndianKey: @NO
            };
            [fm removeItemAtPath:kVoiceWAVPath error:nil];
            NSError *err = nil;
            self.audioRecorder = [[AVAudioRecorder alloc] initWithURL:[NSURL fileURLWithPath:kVoiceWAVPath] settings:settings error:&err];
            if (err || ![self.audioRecorder record]) {
                [self showAlertWithTitle:@"Recording Failed" message:err.localizedDescription ?: @"Could not start microphone."];
                return;
            }

            UIAlertController *recAlert = [UIAlertController alertControllerWithTitle:@"Listening Offline..."
                                                                              message:@"Speak now, then tap Stop & Send."
                                                                       preferredStyle:UIAlertControllerStyleAlert];
            [recAlert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) {
                [self.audioRecorder stop];
                self.audioRecorder = nil;
                [session setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
            }]];
            [recAlert addAction:[UIAlertAction actionWithTitle:@"Stop & Send" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                [self.audioRecorder stop];
                self.audioRecorder = nil;
                [session setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
                [self transcribeAndSendVoiceAtPath:kVoiceWAVPath modelPath:whisperModelPath];
            }]];
            [self presentViewController:recAlert animated:YES completion:nil];
        });
    }];
}

- (void)transcribeAndSendVoiceAtPath:(NSString *)wavPath modelPath:(NSString *)modelPath {
    UIAlertController *busy = [UIAlertController alertControllerWithTitle:@"Transcribing Offline..." message:@"Running whisper.cpp on device..." preferredStyle:UIAlertControllerStyleAlert];
    [self presentViewController:busy animated:YES completion:nil];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int pipefd[2];
        NSString *transcript = @"";
        if (pipe(pipefd) == 0) {
            posix_spawn_file_actions_t actions;
            posix_spawn_file_actions_init(&actions);
            posix_spawn_file_actions_adddup2(&actions, pipefd[1], STDOUT_FILENO);
            posix_spawn_file_actions_addclose(&actions, pipefd[0]);
            posix_spawn_file_actions_addclose(&actions, pipefd[1]);

            const char *threads = SiriAIIsA10() ? "2" : "4";
            const char *args[] = {
                kWhisperBin.UTF8String,
                "-m", modelPath.UTF8String,
                "-f", wavPath.UTF8String,
                "-t", threads,
                "-nt",
                "--no-prints",
                NULL
            };
            pid_t pid = 0;
            if (posix_spawn(&pid, kWhisperBin.UTF8String, &actions, NULL, (char *const *)args, environ) == 0) {
                close(pipefd[1]);
                NSMutableData *outData = [NSMutableData data];
                char buf[1024];
                ssize_t n;
                while ((n = read(pipefd[0], buf, sizeof(buf))) > 0) {
                    [outData appendBytes:buf length:(NSUInteger)n];
                }
                close(pipefd[0]);
                int status = 0;
                waitpid(pid, &status, 0);
                transcript = [[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding] ?: @"";
            } else {
                close(pipefd[0]);
                close(pipefd[1]);
            }
            posix_spawn_file_actions_destroy(&actions);
        }

        transcript = [transcript stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        dispatch_async(dispatch_get_main_queue(), ^{
            [busy dismissViewControllerAnimated:YES completion:^{
                if (transcript.length == 0) {
                    [self showAlertWithTitle:@"No Speech Detected" message:@"Try speaking closer to the mic or type your question."];
                } else {
                    [self sendOfflinePrompt:transcript];
                }
            }];
        });
    });
}

- (void)openOfflineChat {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Offline SiriAI (No Siri)"
                                                                   message:@"Bypasses Apple Siri completely. Works with Wi-Fi off."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Type a message...";
        tf.returnKeyType = UIReturnKeySend;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Send Text" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *text = alert.textFields.firstObject.text ?: @"";
        [self sendOfflinePrompt:text];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Talk Offline (Mic)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self startOfflineVoiceCapture];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)respringDevice {
    [self stopLocalServerSilently];
    pid_t pid;
    if ([[NSFileManager defaultManager] isExecutableFileAtPath:@"/usr/bin/sbreload"]) {
        const char *args[] = {"sbreload", NULL};
        posix_spawn(&pid, "/usr/bin/sbreload", NULL, NULL, (char *const *)args, environ);
    } else {
        const char *args[] = {"killall", "-9", "SpringBoard", NULL};
        posix_spawn(&pid, "/usr/bin/killall", NULL, NULL, (char *const *)args, environ);
    }
}

@end
