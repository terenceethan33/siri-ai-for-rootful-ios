#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <dlfcn.h>
#import <objc/runtime.h>

@interface AFUISiriCompactViewController : UIViewController
@end

@interface AFUISiriViewController : UIViewController
@end

@interface AFUISiriCompactView : UIView
@end

@interface SiriUISnippetViewController : UIViewController
@end

@interface VSSpeechSynthesizer : NSObject
- (void)startSpeakingString:(NSString *)string toURL:(NSURL *)url withLanguageCode:(NSString *)code error:(NSError **)error;
- (void)stopSpeakingAtNextBoundary:(int)boundary synchronously:(BOOL)sync error:(NSError **)error;
@property (nonatomic, assign) float rate;
@property (nonatomic, assign) float pitch;
@property (nonatomic, assign) float volume;
@end

static NSString *const kPrefsDomain = @"com.terenceethan33.siriai";
static const NSInteger kOverlayTag = 994422;

static BOOL sEnabled = YES;
static BOOL sUseLocalAI = NO;
static NSString *sLocalServerURL = @"http://127.0.0.1:8080/v1/chat/completions";
static NSString *sLocalModel = @"gemma-3-270m-q4";
static NSInteger sAPIProvider = 0; // 0 = Gemini, 1 = ChatGPT (beta)
static NSString *sGeminiAPIKey = @"";
static NSString *sGeminiModel = @"gemini-3.5-flash";
static NSString *sGeminiThinking = @"LOW";
static NSString *sOpenAIAPIKey = @"";
static NSString *sChatGPTModel = @"gpt-4.1-mini";
static NSString *sSelectedVoice = @"default";

static AVSpeechSynthesizer *sAVSynthesizer = nil;
static id sVSSynthesizer = nil;
static NSURLSessionDataTask *sActiveTask = nil;

static void SiriAILoadPrefs(void) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsDomain);

    CFPropertyListRef enabledRef = CFPreferencesCopyAppValue(CFSTR("enabled"), (__bridge CFStringRef)kPrefsDomain);
    sEnabled = enabledRef ? [(__bridge_transfer NSNumber *)enabledRef boolValue] : YES;

    CFPropertyListRef localRef = CFPreferencesCopyAppValue(CFSTR("useLocalAI"), (__bridge CFStringRef)kPrefsDomain);
    sUseLocalAI = localRef ? [(__bridge_transfer NSNumber *)localRef boolValue] : NO;

    NSString *localURL = (__bridge_transfer NSString *)CFPreferencesCopyAppValue(CFSTR("localServerURL"), (__bridge CFStringRef)kPrefsDomain);
    sLocalServerURL = localURL.length > 0 ? localURL : @"http://127.0.0.1:8080/v1/chat/completions";

    NSString *localModel = (__bridge_transfer NSString *)CFPreferencesCopyAppValue(CFSTR("localModel"), (__bridge CFStringRef)kPrefsDomain);
    sLocalModel = localModel.length > 0 ? localModel : @"gemma-3-270m-q4";

    CFPropertyListRef providerRef = CFPreferencesCopyAppValue(CFSTR("apiProvider"), (__bridge CFStringRef)kPrefsDomain);
    sAPIProvider = providerRef ? [(__bridge_transfer NSNumber *)providerRef integerValue] : 0;

    NSString *gKey = (__bridge_transfer NSString *)CFPreferencesCopyAppValue(CFSTR("geminiAPIKey"), (__bridge CFStringRef)kPrefsDomain);
    sGeminiAPIKey = gKey ?: @"";

    NSString *gModel = (__bridge_transfer NSString *)CFPreferencesCopyAppValue(CFSTR("geminiModel"), (__bridge CFStringRef)kPrefsDomain);
    sGeminiModel = gModel.length > 0 ? gModel : @"gemini-3.5-flash";

    NSString *gThink = (__bridge_transfer NSString *)CFPreferencesCopyAppValue(CFSTR("geminiThinking"), (__bridge CFStringRef)kPrefsDomain);
    sGeminiThinking = gThink.length > 0 ? gThink : @"LOW";

    NSString *oKey = (__bridge_transfer NSString *)CFPreferencesCopyAppValue(CFSTR("openaiAPIKey"), (__bridge CFStringRef)kPrefsDomain);
    sOpenAIAPIKey = oKey ?: @"";

    NSString *cModel = (__bridge_transfer NSString *)CFPreferencesCopyAppValue(CFSTR("chatgptModel"), (__bridge CFStringRef)kPrefsDomain);
    sChatGPTModel = cModel.length > 0 ? cModel : @"gpt-4.1-mini";

    NSString *voice = (__bridge_transfer NSString *)CFPreferencesCopyAppValue(CFSTR("selectedVoice"), (__bridge CFStringRef)kPrefsDomain);
    sSelectedVoice = voice.length > 0 ? voice : @"default";
}

static void SiriAIStopSpeech(void) {
    if (sAVSynthesizer && sAVSynthesizer.isSpeaking) {
        [sAVSynthesizer stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    }
    if (sVSSynthesizer && [sVSSynthesizer respondsToSelector:@selector(stopSpeakingAtNextBoundary:synchronously:error:)]) {
        NSError *err = nil;
        [sVSSynthesizer stopSpeakingAtNextBoundary:0 synchronously:NO error:&err];
    }
}

static void SiriAISpeakText(NSString *text) {
    if (text.length == 0) return;

    dispatch_async(dispatch_get_main_queue(), ^{
        SiriAIStopSpeech();

        AVAudioSession *session = [AVAudioSession sharedInstance];
        NSError *sessionErr = nil;
        [session setCategory:AVAudioSessionCategoryPlayback
                 withOptions:AVAudioSessionCategoryOptionDuckOthers
                       error:&sessionErr];
        [session setActive:YES error:&sessionErr];

        float rate = 0.50f;
        float pitch = 1.0f;
        if ([sSelectedVoice isEqualToString:@"preset_bright"]) {
            pitch = 1.15f;
        } else if ([sSelectedVoice isEqualToString:@"preset_deep"]) {
            pitch = 0.85f;
        } else if ([sSelectedVoice isEqualToString:@"preset_fast"]) {
            rate = 0.58f;
        }

        if ([sSelectedVoice isEqualToString:@"default"] || [sSelectedVoice hasPrefix:@"preset_"]) {
            static dispatch_once_t onceToken;
            dispatch_once(&onceToken, ^{
                dlopen("/System/Library/PrivateFrameworks/VoiceServices.framework/VoiceServices", RTLD_LAZY);
            });
            Class vsClass = NSClassFromString(@"VSSpeechSynthesizer");
            if (vsClass) {
                if (!sVSSynthesizer) {
                    sVSSynthesizer = [[vsClass alloc] init];
                }
                if (sVSSynthesizer) {
                    if ([sVSSynthesizer respondsToSelector:@selector(setRate:)]) {
                        ((VSSpeechSynthesizer *)sVSSynthesizer).rate = (rate == 0.58f) ? 1.15f : 1.0f;
                    }
                    if ([sVSSynthesizer respondsToSelector:@selector(setPitch:)]) {
                        ((VSSpeechSynthesizer *)sVSSynthesizer).pitch = pitch;
                    }
                    if ([sVSSynthesizer respondsToSelector:@selector(setVolume:)]) {
                        ((VSSpeechSynthesizer *)sVSSynthesizer).volume = 1.0f;
                    }
                    NSError *err = nil;
                    [sVSSynthesizer startSpeakingString:text toURL:nil withLanguageCode:@"en-US" error:&err];
                    if (!err) return;
                }
            }
        }

        if (!sAVSynthesizer) {
            sAVSynthesizer = [[AVSpeechSynthesizer alloc] init];
        }
        AVSpeechUtterance *utterance = [AVSpeechUtterance speechUtteranceWithString:text];
        utterance.rate = rate;
        utterance.pitchMultiplier = pitch;

        AVSpeechSynthesisVoice *chosenVoice = nil;
        if (sSelectedVoice.length > 0 && ![sSelectedVoice isEqualToString:@"default"] && ![sSelectedVoice hasPrefix:@"preset_"]) {
            chosenVoice = [AVSpeechSynthesisVoice voiceWithIdentifier:sSelectedVoice];
        }
        if (!chosenVoice) {
            for (AVSpeechSynthesisVoice *v in [AVSpeechSynthesisVoice speechVoices]) {
                if ([v.language hasPrefix:@"en"] && v.quality == AVSpeechSynthesisVoiceQualityEnhanced) {
                    chosenVoice = v;
                    break;
                }
            }
        }
        if (!chosenVoice) {
            chosenVoice = [AVSpeechSynthesisVoice voiceWithLanguage:@"en-US"];
        }
        utterance.voice = chosenVoice;
        [sAVSynthesizer speakUtterance:utterance];
    });
}

static NSString *SiriAIResolvedGeminiModel(NSString *modelID) {
    if ([modelID isEqualToString:@"gemini-3.1-pro"]) {
        return @"gemini-3.1-pro-preview";
    }
    return modelID.length > 0 ? modelID : @"gemini-3.5-flash";
}

static NSString *SiriAIResolvedThinkingLevel(NSString *modelID, NSString *level) {
    NSString *upper = [level uppercaseString];
    BOOL isGemini4 = [modelID hasPrefix:@"gemini-4"];
    if ([upper isEqualToString:@"OFF"]) {
        return isGemini4 ? @"LOW" : @"MINIMAL";
    }
    if ([upper isEqualToString:@"LOW"] || [upper isEqualToString:@"MEDIUM"] || [upper isEqualToString:@"HIGH"]) {
        return upper;
    }
    return @"LOW";
}

static UIView *SiriAIGetKeyWindow(void) {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]] && scene.activationState == UISceneActivationStateForegroundActive) {
            UIWindowScene *ws = (UIWindowScene *)scene;
            NSArray<UIWindow *> *windows = [ws valueForKey:@"windows"];
            for (UIWindow *win in windows) {
                if (win.isKeyWindow) return win;
            }
            if (windows.count > 0) return windows.firstObject;
        }
    }
    return nil;
}

static void SiriAIDismissOverlay(UIView *hostView) {
    if (!hostView) return;
    UIView *existing = [hostView viewWithTag:kOverlayTag];
    if (existing) [existing removeFromSuperview];
}

static void SiriAIShowBottomBox(UIView *hostView, NSString *text) {
    if (!hostView || text.length == 0) return;

    dispatch_async(dispatch_get_main_queue(), ^{
        SiriAIDismissOverlay(hostView);

        CGFloat w = hostView.bounds.size.width;
        CGFloat safeBottom = 34.0;
        if (@available(iOS 11.0, *)) {
            safeBottom = MAX(hostView.safeAreaInsets.bottom, 20.0);
        }

        UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
        UIVisualEffectView *box = [[UIVisualEffectView alloc] initWithEffect:blur];
        box.tag = kOverlayTag;
        box.layer.cornerRadius = 22.0;
        box.layer.masksToBounds = YES;
        box.layer.borderWidth = 0.6;
        box.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
        box.translatesAutoresizingMaskIntoConstraints = NO;

        UIScrollView *scroll = [[UIScrollView alloc] init];
        scroll.translatesAutoresizingMaskIntoConstraints = NO;
        [box.contentView addSubview:scroll];

        UILabel *label = [[UILabel alloc] init];
        label.text = text;
        label.textColor = [UIColor whiteColor];
        label.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightRegular];
        label.numberOfLines = 0;
        label.translatesAutoresizingMaskIntoConstraints = NO;
        [scroll addSubview:label];

        [hostView addSubview:box];

        CGFloat maxHeight = MIN(hostView.bounds.size.height * 0.42, 320.0);
        [NSLayoutConstraint activateConstraints:@[
            [box.leadingAnchor constraintEqualToAnchor:hostView.leadingAnchor constant:16.0],
            [box.trailingAnchor constraintEqualToAnchor:hostView.trailingAnchor constant:-16.0],
            [box.bottomAnchor constraintEqualToAnchor:hostView.bottomAnchor constant:-(safeBottom + 64.0)],
            [box.heightAnchor constraintLessThanOrEqualToConstant:maxHeight],

            [scroll.topAnchor constraintEqualToAnchor:box.contentView.topAnchor constant:14.0],
            [scroll.bottomAnchor constraintEqualToAnchor:box.contentView.bottomAnchor constant:-14.0],
            [scroll.leadingAnchor constraintEqualToAnchor:box.contentView.leadingAnchor constant:16.0],
            [scroll.trailingAnchor constraintEqualToAnchor:box.contentView.trailingAnchor constant:-16.0],

            [label.topAnchor constraintEqualToAnchor:scroll.topAnchor],
            [label.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor],
            [label.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
            [label.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
            [label.widthAnchor constraintEqualToAnchor:scroll.widthAnchor],
        ]];

        CGSize fitSize = [label sizeThatFits:CGSizeMake(MAX(w - 64.0, 200.0), CGFLOAT_MAX)];
        CGFloat desiredHeight = MIN(fitSize.height + 28.0, maxHeight);
        [box.heightAnchor constraintEqualToConstant:MAX(desiredHeight, 56.0)].active = YES;
    });
}

static void SiriAIQueryBackend(NSString *prompt, UIView *hostView) {
    if (prompt.length == 0) return;
    SiriAILoadPrefs();
    if (!sEnabled) return;

    if (sActiveTask) {
        [sActiveTask cancel];
        sActiveTask = nil;
    }

    NSURL *url = nil;
    NSMutableURLRequest *req = nil;
    NSDictionary *body = nil;
    BOOL usingOpenAIFormat = NO;

    if (sUseLocalAI) {
        url = [NSURL URLWithString:sLocalServerURL];
        if (!url) {
            SiriAIShowBottomBox(hostView, @"Invalid Local AI Server URL in Settings.");
            return;
        }
        usingOpenAIFormat = YES;
        body = @{
            @"model": sLocalModel ?: @"gemma-3-270m-q4",
            @"messages": @[
                @{@"role": @"system", @"content": @"You are a concise voice assistant. Reply briefly in plain text."},
                @{@"role": @"user", @"content": prompt}
            ],
            @"max_tokens": @180,
            @"temperature": @0.7
        };
        req = [NSMutableURLRequest requestWithURL:url];
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    } else if (sAPIProvider == 1) {
        if (sOpenAIAPIKey.length == 0) {
            SiriAIShowBottomBox(hostView, @"Add your OpenAI API key in SiriAI Settings.");
            return;
        }
        url = [NSURL URLWithString:@"https://api.openai.com/v1/chat/completions"];
        usingOpenAIFormat = YES;
        body = @{
            @"model": sChatGPTModel ?: @"gpt-4.1-mini",
            @"messages": @[
                @{@"role": @"system", @"content": @"You are a concise voice assistant. Reply briefly in plain text."},
                @{@"role": @"user", @"content": prompt}
            ],
            @"max_tokens": @300
        };
        req = [NSMutableURLRequest requestWithURL:url];
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        [req setValue:[NSString stringWithFormat:@"Bearer %@", sOpenAIAPIKey] forHTTPHeaderField:@"Authorization"];
    } else {
        if (sGeminiAPIKey.length == 0) {
            SiriAIShowBottomBox(hostView, @"Add your Gemini API key in SiriAI Settings.");
            return;
        }
        NSString *resolvedModel = SiriAIResolvedGeminiModel(sGeminiModel);
        NSString *endpoint = @"https://generativelanguage.googleapis.com/v1beta/models";
        NSString *urlStr = [NSString stringWithFormat:@"%@/%@:generateContent?key=%@", endpoint, resolvedModel, sGeminiAPIKey];
        url = [NSURL URLWithString:urlStr];
        NSString *thinkLevel = SiriAIResolvedThinkingLevel(resolvedModel, sGeminiThinking);
        body = @{
            @"contents": @[
                @{
                    @"parts": @[
                        @{@"text": prompt}
                    ]
                }
            ],
            @"generationConfig": @{
                @"thinkingConfig": @{
                    @"thinkingLevel": thinkLevel
                }
            }
        };
        req = [NSMutableURLRequest requestWithURL:url];
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    }

    req.HTTPMethod = @"POST";
    req.timeoutInterval = 90.0;
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    NSURLSessionConfiguration *config = [NSURLSessionConfiguration defaultSessionConfiguration];
    config.timeoutIntervalForRequest = 90.0;
    config.timeoutIntervalForResource = 90.0;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];

    sActiveTask = [session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error) {
            if (error.code == NSURLErrorCancelled) return;
            NSString *msg = sUseLocalAI
                ? [NSString stringWithFormat:@"Local AI error: %@\nMake sure you tapped Start Local Server in Settings.", error.localizedDescription]
                : [NSString stringWithFormat:@"Request error: %@", error.localizedDescription];
            SiriAIShowBottomBox(hostView, msg);
            return;
        }
        if (!data) {
            SiriAIShowBottomBox(hostView, @"Empty response from AI server.");
            return;
        }

        NSError *jsonErr = nil;
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonErr];
        if (jsonErr || ![json isKindOfClass:[NSDictionary class]]) {
            SiriAIShowBottomBox(hostView, @"Could not parse AI response.");
            return;
        }

        NSString *reply = nil;
        if (usingOpenAIFormat) {
            NSArray *choices = json[@"choices"];
            if ([choices isKindOfClass:[NSArray class]] && choices.count > 0) {
                reply = choices[0][@"message"][@"content"];
            }
            if (!reply && json[@"error"][@"message"]) {
                reply = [NSString stringWithFormat:@"Error: %@", json[@"error"][@"message"]];
            }
        } else {
            NSArray *candidates = json[@"candidates"];
            if ([candidates isKindOfClass:[NSArray class]] && candidates.count > 0) {
                NSArray *parts = candidates[0][@"content"][@"parts"];
                if ([parts isKindOfClass:[NSArray class]] && parts.count > 0) {
                    reply = parts[0][@"text"];
                }
            }
            if (!reply && json[@"error"][@"message"]) {
                reply = [NSString stringWithFormat:@"Gemini Error: %@", json[@"error"][@"message"]];
            }
        }

        if (reply.length == 0) {
            reply = @"No answer returned.";
        }
        reply = [reply stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        SiriAIShowBottomBox(hostView, reply);
        SiriAISpeakText(reply);
    }];
    [sActiveTask resume];
}

%hook AFUISiriCompactViewController

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    SiriAIStopSpeech();
    if (sActiveTask) {
        [sActiveTask cancel];
        sActiveTask = nil;
    }
    SiriAIDismissOverlay(self.view ?: SiriAIGetKeyWindow());
}

- (void)userUtteranceDidFinish:(id)utterance {
    %orig;
    SiriAILoadPrefs();
    if (!sEnabled) return;

    NSString *text = nil;
    if ([utterance respondsToSelector:@selector(bestTextInterpretation)]) {
        text = [utterance performSelector:@selector(bestTextInterpretation)];
    } else if ([utterance isKindOfClass:[NSString class]]) {
        text = (NSString *)utterance;
    }
    if (text.length > 0) {
        SiriAIQueryBackend(text, self.view ?: SiriAIGetKeyWindow());
    }
}

%end

%hook AFUISiriViewController

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    SiriAIStopSpeech();
    if (sActiveTask) {
        [sActiveTask cancel];
        sActiveTask = nil;
    }
    SiriAIDismissOverlay(self.view ?: SiriAIGetKeyWindow());
}

%end

%hook SiriUISnippetViewController

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    SiriAILoadPrefs();
    if (sEnabled && self.view) {
        self.view.hidden = YES;
        self.view.alpha = 0.0;
    }
}

%end

static void SiriAIPrefsChangedCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    SiriAILoadPrefs();
}

%ctor {
    SiriAILoadPrefs();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                    NULL,
                                    SiriAIPrefsChangedCallback,
                                    CFSTR("com.terenceethan33.siriai/prefsChanged"),
                                    NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
}
