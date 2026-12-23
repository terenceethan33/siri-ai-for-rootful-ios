#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <arpa/inet.h>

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
static BOOL sUseClassicSiri = NO;
static BOOL sAllowCellular = YES;
static BOOL sUseLocalAI = NO;
static NSString *sLocalServerURL = @"http://127.0.0.1:8080/v1/chat/completions";
static NSString *sLocalModel = @"smollm2-135m-q4";
static NSInteger sAPIProvider = 0; // 0 = Gemini, 1 = ChatGPT, 2 = OpenRouter
static NSString *sGeminiAPIKey = @"";
static NSString *sGeminiModel = @"gemini-3.5-flash";
static NSString *sGeminiThinking = @"LOW";
static NSString *sOpenAIAPIKey = @"";
static NSString *sChatGPTModel = @"gpt-4.1-mini";
static NSString *sOpenRouterAPIKey = @"";
static NSString *sOpenRouterModel = @"openai/gpt-4o-mini";
static NSString *sSelectedVoice = @"default";

static AVSpeechSynthesizer *sAVSynthesizer = nil;
static id sVSSynthesizer = nil;
static NSURLSessionDataTask *sActiveTask = nil;

static BOOL SiriAIPrefBool(CFStringRef key, BOOL fallback) {
    id val = (__bridge_transfer id)CFPreferencesCopyAppValue(key, (__bridge CFStringRef)kPrefsDomain);
    return [val isKindOfClass:[NSNumber class]] ? [(NSNumber *)val boolValue] : fallback;
}

static NSInteger SiriAIPrefInt(CFStringRef key, NSInteger fallback) {
    id val = (__bridge_transfer id)CFPreferencesCopyAppValue(key, (__bridge CFStringRef)kPrefsDomain);
    return [val isKindOfClass:[NSNumber class]] ? [(NSNumber *)val integerValue] : fallback;
}

static NSString *SiriAIPrefString(CFStringRef key, NSString *fallback) {
    id val = (__bridge_transfer id)CFPreferencesCopyAppValue(key, (__bridge CFStringRef)kPrefsDomain);
    return ([val isKindOfClass:[NSString class]] && ((NSString *)val).length > 0) ? (NSString *)val : fallback;
}

static void SiriAILoadPrefs(void) {
    @try {
        CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsDomain);
        sEnabled = SiriAIPrefBool(CFSTR("enabled"), YES);
        sUseClassicSiri = SiriAIPrefBool(CFSTR("useClassicSiri"), NO);
        sAllowCellular = SiriAIPrefBool(CFSTR("allowCellular"), YES);
        sUseLocalAI = SiriAIPrefBool(CFSTR("useLocalAI"), NO);
        sLocalServerURL = SiriAIPrefString(CFSTR("localServerURL"), @"http://127.0.0.1:8080/v1/chat/completions");
        sLocalModel = SiriAIPrefString(CFSTR("localModel"), @"smollm2-135m-q4");
        sAPIProvider = SiriAIPrefInt(CFSTR("apiProvider"), 0);
        sGeminiAPIKey = SiriAIPrefString(CFSTR("geminiAPIKey"), @"");
        sGeminiModel = SiriAIPrefString(CFSTR("geminiModel"), @"gemini-3.5-flash");
        sGeminiThinking = SiriAIPrefString(CFSTR("geminiThinking"), @"LOW");
        sOpenAIAPIKey = SiriAIPrefString(CFSTR("openaiAPIKey"), @"");
        sChatGPTModel = SiriAIPrefString(CFSTR("chatgptModel"), @"gpt-4.1-mini");
        sOpenRouterAPIKey = SiriAIPrefString(CFSTR("openrouterAPIKey"), @"");
        sOpenRouterModel = SiriAIPrefString(CFSTR("openrouterModel"), @"openai/gpt-4o-mini");
        sSelectedVoice = SiriAIPrefString(CFSTR("selectedVoice"), @"default");
    } @catch (NSException *exception) {
        sEnabled = NO;
    }
}

static NSInteger SiriAINetworkState(void) {
    BOOL hasWiFi = NO;
    BOOL hasCellular = NO;
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) == 0) {
        struct ifaddrs *addr = interfaces;
        while (addr != NULL) {
            if (addr->ifa_addr && addr->ifa_addr->sa_family == AF_INET && (addr->ifa_flags & IFF_UP)) {
                NSString *name = [NSString stringWithUTF8String:addr->ifa_name];
                if ([name isEqualToString:@"en0"]) hasWiFi = YES;
                else if ([name hasPrefix:@"pdp_ip"]) hasCellular = YES;
            }
            addr = addr->ifa_next;
        }
        freeifaddrs(interfaces);
    }
    if (hasWiFi) return 1;
    if (hasCellular) return 2;
    return 0;
}

static void SiriAIStopSpeech(void) {
    if (sAVSynthesizer && sAVSynthesizer.isSpeaking) {
        [sAVSynthesizer stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    }
    if (sVSSynthesizer && [sVSSynthesizer respondsToSelector:@selector(stopSpeakingAtNextBoundary:synchronously:error:)]) {
        NSError *err = nil;
        [sVSSynthesizer stopSpeakingAtNextBoundary:0 synchronously:NO error:&err];
    }
    [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
}

static void SiriAISpeakText(NSString *text) {
    if (text.length == 0) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        SiriAIStopSpeech();
        AVAudioSession *session = [AVAudioSession sharedInstance];
        [session setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionDuckOthers error:nil];
        [session setActive:YES error:nil];

        float rate = 0.50f, pitch = 1.0f;
        if ([sSelectedVoice isEqualToString:@"preset_bright"]) pitch = 1.15f;
        else if ([sSelectedVoice isEqualToString:@"preset_deep"]) pitch = 0.85f;
        else if ([sSelectedVoice isEqualToString:@"preset_fast"]) rate = 0.58f;

        if ([sSelectedVoice isEqualToString:@"default"] || [sSelectedVoice hasPrefix:@"preset_"]) {
            static dispatch_once_t onceToken;
            dispatch_once(&onceToken, ^{
                dlopen("/System/Library/PrivateFrameworks/VoiceServices.framework/VoiceServices", RTLD_LAZY);
            });
            Class vsClass = NSClassFromString(@"VSSpeechSynthesizer");
            if (vsClass) {
                if (!sVSSynthesizer) sVSSynthesizer = [[vsClass alloc] init];
                if (sVSSynthesizer) {
                    if ([sVSSynthesizer respondsToSelector:@selector(setRate:)]) ((VSSpeechSynthesizer *)sVSSynthesizer).rate = (rate == 0.58f) ? 1.15f : 1.0f;
                    if ([sVSSynthesizer respondsToSelector:@selector(setPitch:)]) ((VSSpeechSynthesizer *)sVSSynthesizer).pitch = pitch;
                    if ([sVSSynthesizer respondsToSelector:@selector(setVolume:)]) ((VSSpeechSynthesizer *)sVSSynthesizer).volume = 1.0f;
                    NSError *err = nil;
                    [sVSSynthesizer startSpeakingString:text toURL:nil withLanguageCode:@"en-US" error:&err];
                    if (!err) return;
                }
            }
        }

        if (!sAVSynthesizer) sAVSynthesizer = [[AVSpeechSynthesizer alloc] init];
        AVSpeechUtterance *u = [AVSpeechUtterance speechUtteranceWithString:text];
        u.rate = rate;
        u.pitchMultiplier = pitch;
        if (![sSelectedVoice isEqualToString:@"default"] && ![sSelectedVoice hasPrefix:@"preset_"]) {
            u.voice = [AVSpeechSynthesisVoice voiceWithIdentifier:sSelectedVoice];
        }
        if (!u.voice) {
            for (AVSpeechSynthesisVoice *v in [AVSpeechSynthesisVoice speechVoices]) {
                if ([v.language hasPrefix:@"en"] && v.quality == AVSpeechSynthesisVoiceQualityEnhanced) { u.voice = v; break; }
            }
        }
        if (!u.voice) u.voice = [AVSpeechSynthesisVoice voiceWithLanguage:@"en-US"];
        [sAVSynthesizer speakUtterance:u];
    });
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
        if (@available(iOS 11.0, *)) safeBottom = MAX(hostView.safeAreaInsets.bottom, 20.0);

        UIVisualEffectView *box = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark]];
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
        [box.heightAnchor constraintEqualToConstant:MAX(MIN(fitSize.height + 28.0, maxHeight), 56.0)].active = YES;
    });
}

static void SiriAIQueryBackend(NSString *prompt, UIView *hostView) {
    if (prompt.length == 0) return;
    SiriAILoadPrefs();
    if (!sEnabled || sUseClassicSiri) return;

    if (sActiveTask) { [sActiveTask cancel]; sActiveTask = nil; }

    NSInteger net = SiriAINetworkState();
    BOOL useLocal = sUseLocalAI || (net == 0) || (net == 2 && !sAllowCellular);

    NSURL *url = nil;
    NSMutableURLRequest *req = nil;
    NSDictionary *body = nil;
    BOOL openAIFormat = YES;

    if (useLocal) {
        url = [NSURL URLWithString:sLocalServerURL];
        if (!url) { SiriAIShowBottomBox(hostView, @"Invalid Local URL in SiriAI Settings."); return; }
        body = @{@"model": sLocalModel ?: @"smollm2-135m-q4", @"messages": @[@{@"role": @"user", @"content": prompt}], @"max_tokens": @80, @"temperature": @0.7, @"stream": @NO};
        req = [NSMutableURLRequest requestWithURL:url];
    } else if (sAPIProvider == 2) {
        if (sOpenRouterAPIKey.length == 0) { SiriAIShowBottomBox(hostView, @"Add your OpenRouter API key in SiriAI Settings."); return; }
        url = [NSURL URLWithString:@"https://openrouter.ai/api/v1/chat/completions"];
        body = @{@"model": sOpenRouterModel ?: @"openai/gpt-4o-mini", @"messages": @[@{@"role": @"user", @"content": prompt}], @"max_tokens": @300};
        req = [NSMutableURLRequest requestWithURL:url];
        [req setValue:[NSString stringWithFormat:@"Bearer %@", sOpenRouterAPIKey] forHTTPHeaderField:@"Authorization"];
        [req setValue:@"https://github.com/terenceethan33/siri-ai-for-rootful-ios" forHTTPHeaderField:@"HTTP-Referer"];
        [req setValue:@"SiriAI" forHTTPHeaderField:@"X-Title"];
    } else if (sAPIProvider == 1) {
        if (sOpenAIAPIKey.length == 0) { SiriAIShowBottomBox(hostView, @"Add your OpenAI API key in SiriAI Settings."); return; }
        url = [NSURL URLWithString:@"https://api.openai.com/v1/chat/completions"];
        body = @{@"model": sChatGPTModel ?: @"gpt-4.1-mini", @"messages": @[@{@"role": @"user", @"content": prompt}], @"max_tokens": @300};
        req = [NSMutableURLRequest requestWithURL:url];
        [req setValue:[NSString stringWithFormat:@"Bearer %@", sOpenAIAPIKey] forHTTPHeaderField:@"Authorization"];
    } else {
        openAIFormat = NO;
        if (sGeminiAPIKey.length == 0) { SiriAIShowBottomBox(hostView, @"Add your Gemini API key in SiriAI Settings."); return; }
        NSString *model = [sGeminiModel isEqualToString:@"gemini-3.1-pro"] ? @"gemini-3.1-pro-preview" : sGeminiModel;
        NSString *think = [sGeminiThinking uppercaseString];
        if ([think isEqualToString:@"OFF"]) think = [model hasPrefix:@"gemini-4"] ? @"LOW" : @"MINIMAL";
        NSString *ep = @"https://generativelanguage.googleapis.com/v1beta/models";
        url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/%@:generateContent?key=%@", ep, model, sGeminiAPIKey]];
        body = @{@"contents": @[@{@"parts": @[@{@"text": prompt}]}], @"generationConfig": @{@"thinkingConfig": @{@"thinkingLevel": think}}};
        req = [NSMutableURLRequest requestWithURL:url];
    }

    req.HTTPMethod = @"POST";
    req.timeoutInterval = 90.0;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
    cfg.timeoutIntervalForRequest = 90.0;
    cfg.timeoutIntervalForResource = 90.0;
    sActiveTask = [[NSURLSession sessionWithConfiguration:cfg] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error) {
            if (error.code == NSURLErrorCancelled) return;
            SiriAIShowBottomBox(hostView, [NSString stringWithFormat:@"Error: %@", error.localizedDescription]);
            return;
        }
        NSInteger statusCode = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        NSString *rawText = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
        NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSString *reply = nil;
        if ([json isKindOfClass:[NSDictionary class]]) {
            if (openAIFormat) {
                NSArray *choices = json[@"choices"];
                if ([choices isKindOfClass:[NSArray class]] && choices.count > 0) {
                    id msg = choices[0][@"message"];
                    if ([msg isKindOfClass:[NSDictionary class]] && [msg[@"content"] isKindOfClass:[NSString class]]) reply = msg[@"content"];
                    if (reply.length == 0 && [choices[0][@"text"] isKindOfClass:[NSString class]]) reply = choices[0][@"text"];
                }
            } else {
                NSArray *cands = json[@"candidates"];
                if ([cands isKindOfClass:[NSArray class]] && cands.count > 0) {
                    NSArray *parts = cands[0][@"content"][@"parts"];
                    if ([parts isKindOfClass:[NSArray class]] && parts.count > 0 && [parts[0][@"text"] isKindOfClass:[NSString class]]) reply = parts[0][@"text"];
                }
            }
            if (reply.length == 0 && [json[@"error"] isKindOfClass:[NSDictionary class]] && [json[@"error"][@"message"] isKindOfClass:[NSString class]]) {
                reply = [NSString stringWithFormat:@"Server (HTTP %ld): %@", (long)statusCode, json[@"error"][@"message"]];
            }
        }
        if (reply.length == 0) {
            NSString *snip = rawText.length > 220 ? [rawText substringToIndex:220] : rawText;
            reply = [NSString stringWithFormat:@"Empty reply (HTTP %ld): %@", (long)statusCode, snip.length > 0 ? snip : @"<empty body>"];
        }
        reply = [reply stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        SiriAIShowBottomBox(hostView, reply);
        if (statusCode == 200) SiriAISpeakText(reply);
    }];
    [sActiveTask resume];
}

%hook AFUISiriCompactViewController
- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    SiriAIStopSpeech();
    if (sActiveTask) { [sActiveTask cancel]; sActiveTask = nil; }
    SiriAIDismissOverlay(self.view ?: SiriAIGetKeyWindow());
}
- (void)userUtteranceDidFinish:(id)utterance {
    %orig;
    SiriAILoadPrefs();
    if (!sEnabled || sUseClassicSiri) return;
    NSString *text = nil;
    if ([utterance respondsToSelector:@selector(bestTextInterpretation)]) {
        id interp = [utterance performSelector:@selector(bestTextInterpretation)];
        if ([interp isKindOfClass:[NSString class]]) text = interp;
    } else if ([utterance isKindOfClass:[NSString class]]) {
        text = (NSString *)utterance;
    }
    if (text.length > 0) SiriAIQueryBackend(text, self.view ?: SiriAIGetKeyWindow());
}
%end

%hook AFUISiriViewController
- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    SiriAIStopSpeech();
    if (sActiveTask) { [sActiveTask cancel]; sActiveTask = nil; }
    SiriAIDismissOverlay(self.view ?: SiriAIGetKeyWindow());
}
%end

%hook SiriUISnippetViewController
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    SiriAILoadPrefs();
    if (sEnabled && !sUseClassicSiri && self.view) {
        self.view.hidden = YES;
        self.view.alpha = 0.0;
    }
}
%end

static void SiriAIPrefsChangedCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    SiriAILoadPrefs();
}

%ctor {
    @try {
        SiriAILoadPrefs();
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, SiriAIPrefsChangedCallback, CFSTR("com.terenceethan33.siriai/prefsChanged"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    } @catch (NSException *exception) {
        sEnabled = NO;
    }
}
