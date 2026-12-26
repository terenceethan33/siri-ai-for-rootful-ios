#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <ifaddrs.h>
#import <arpa/inet.h>
#import <net/if.h>
#import <sys/utsname.h>
#import <notify.h>

#define kPrefsSuite @"com.terenceethan33.siriai"
#define kPrefsPlistPath @"/var/mobile/Library/Preferences/com.terenceethan33.siriai.plist"
#define kPrefsChangedNotification1 "com.terenceethan33.siriai/prefsChanged"
#define kPrefsChangedNotification2 "com.terenceethan33.siriai/ReloadPrefs"
#define kSiriAIBoxTag 933015

@interface AFRequestInfo : NSObject
@property (nonatomic, copy) NSString *text;
@end

@interface SAUIUserUtteranceView : UIView
@property (nonatomic, copy) NSString *text;
@end

@interface SAUIAssistantUtteranceView : UIView
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSString *speakableText;
@end

@interface SAUIAddViews : NSObject
@property (nonatomic, copy) NSArray *views;
@end

@interface AFUISiriCompactViewController : UIViewController
@end

@interface AFUISiriViewController : UIViewController
@end

@interface SiriSharedUICompactConversationView : UIView
@end

@interface SiriSharedUICompactAdditionalContentView : UIView
@end

@interface SiriSharedUICompactUserUtteranceView : UIView
@end

@interface SiriUIContentPlatterView : UIView
@end

// -----------------------------------------------------------------------------
// State & Preferences
// -----------------------------------------------------------------------------

static BOOL gEnabled = YES;
static BOOL gAlwaysUseGemini = YES;
static BOOL gSpeakResponse = YES;
static BOOL gUseLocalAI = NO;
static NSString *gProvider = @"gemini";
static NSString *gAPIKey = @"";
static NSString *gOpenAIAPIKey = @"";
static NSString *gModel = @"gemini-3.5-flash";
static NSString *gChatGPTModel = @"gpt-4o-mini";
static NSString *gLocalServerUrl = @"http://127.0.0.1:8080/v1/chat/completions";
static NSString *gLocalModel = @"local";
static NSString *gThinkingLevel = @"low";
static NSString *gVoiceId = @"";
static NSString *gSystemPrompt = @"You are SiriAI. Answer concisely in 1 to 3 clear sentences suitable for voice playback.";

static AVSpeechSynthesizer *gSynthesizer = nil;
static NSString *gLastHandledQuery = nil;
static NSDate *gLastHandledDate = nil;
static NSUInteger gActiveQueryId = 0;
static __weak UIViewController *gActiveSiriVC = nil;

static NSString *deviceHardwareModel(void) {
    struct utsname systemInfo;
    uname(&systemInfo);
    return [NSString stringWithCString:systemInfo.machine encoding:NSUTF8StringEncoding] ?: @"";
}

static BOOL isA10OrOlder(void) {
    NSString *m = deviceHardwareModel();
    return [m hasPrefix:@"iPhone9,"] || [m hasPrefix:@"iPhone8,"] || [m hasPrefix:@"iPad6,"] || [m hasPrefix:@"iPad7,"];
}

static BOOL isA10OrNewer(void) {
    NSString *m = deviceHardwareModel();
    if ([m hasPrefix:@"iPhone"]) {
        NSString *sub = [m substringFromIndex:6];
        return [sub integerValue] >= 9;
    }
    return YES;
}

static BOOL hasInternetConnection(void) {
    struct ifaddrs *interfaces = NULL;
    BOOL online = NO;
    if (getifaddrs(&interfaces) == 0) {
        for (struct ifaddrs *temp = interfaces; temp != NULL; temp = temp->ifa_next) {
            if (temp->ifa_addr && temp->ifa_addr->sa_family == AF_INET) {
                if ((temp->ifa_flags & IFF_UP) && !(temp->ifa_flags & IFF_LOOPBACK)) {
                    NSString *name = [NSString stringWithUTF8String:temp->ifa_name];
                    if ([name isEqualToString:@"en0"] || [name hasPrefix:@"pdp_ip"]) {
                        online = YES;
                        break;
                    }
                }
            }
        }
        freeifaddrs(interfaces);
    }
    return online;
}

static NSString *normalizeModelId(NSString *rawModel) {
    if (![rawModel isKindOfClass:[NSString class]] || rawModel.length == 0) return @"gemini-3.5-flash";
    NSString *trimmed = [[rawModel stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];

    NSDictionary *geminiLibraryMap = @{
        @"gemini-4-carbon": @"gemini-4-carbon",
        @"gemini-4-neon": @"gemini-4-neon",
        @"gemini-4-hydrogen": @"gemini-4-hydrogen",
        @"gemini-3.8-flash": @"gemini-3.8-flash",
        @"gemini-3.7-flash": @"gemini-3.7-flash",
        @"gemini-3.6-flash": @"gemini-3.6-flash",
        @"gemini-3.5-flash": @"gemini-3.5-flash",
        @"gemini-3.5-flash-lite": @"gemini-3.5-flash-lite",
        @"gemini-3.1-pro": @"gemini-3.1-pro-preview",
        @"gemini-3.1-pro-preview": @"gemini-3.1-pro-preview",
        @"gemini-3.1-flash-lite": @"gemini-3.1-flash-lite-preview",
        @"gemini-3.1-flash-lite-preview": @"gemini-3.1-flash-lite-preview"
    };

    NSString *mapped = geminiLibraryMap[trimmed];
    return mapped ? mapped : trimmed;
}

static NSString *resolvedGeminiThinkingLevel(NSString *modelId, NSString *prefLevel) {
    NSString *lvl = [prefLevel isKindOfClass:[NSString class]] ? [prefLevel lowercaseString] : @"low";
    BOOL isGemini4 = [[modelId lowercaseString] hasPrefix:@"gemini-4"];
    if ([lvl isEqualToString:@"off"] || [lvl isEqualToString:@"minimal"]) {
        return isGemini4 ? @"LOW" : @"MINIMAL";
    }
    if ([lvl isEqualToString:@"medium"]) return @"MEDIUM";
    if ([lvl isEqualToString:@"high"]) return @"HIGH";
    return @"LOW";
}

static NSString *safeStringPref(NSDictionary *dict, NSString *key1, NSString *key2) {
    id v1 = dict ? dict[key1] : nil;
    if ([v1 isKindOfClass:[NSString class]] && [(NSString *)v1 length] > 0) {
        return [(NSString *)v1 stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    }
    if (key2) {
        id v2 = dict ? dict[key2] : nil;
        if ([v2 isKindOfClass:[NSString class]] && [(NSString *)v2 length] > 0) {
            return [(NSString *)v2 stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        }
    }
    return @"";
}

static void loadPreferences(void) {
    @try {
        CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsSuite);
        NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:kPrefsPlistPath];
        if (![dict isKindOfClass:[NSDictionary class]]) {
            NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kPrefsSuite];
            dict = [defaults dictionaryRepresentation] ?: @{};
        }

        id enabledVal = dict[@"enabled"];
        gEnabled = [enabledVal respondsToSelector:@selector(boolValue)] ? [enabledVal boolValue] : YES;

        id alwaysVal = dict[@"alwaysUseGemini"] ?: dict[@"alwaysAskGemini"];
        gAlwaysUseGemini = [alwaysVal respondsToSelector:@selector(boolValue)] ? [alwaysVal boolValue] : YES;

        id speakVal = dict[@"speakResponse"];
        gSpeakResponse = [speakVal respondsToSelector:@selector(boolValue)] ? [speakVal boolValue] : YES;

        id localVal = dict[@"useLocalAI"];
        gUseLocalAI = [localVal respondsToSelector:@selector(boolValue)] ? [localVal boolValue] : NO;

        NSString *prov = safeStringPref(dict, @"provider", nil);
        gProvider = (prov.length > 0) ? [prov lowercaseString] : @"gemini";

        gAPIKey = safeStringPref(dict, @"geminiApiKey", @"apiKey");
        gOpenAIAPIKey = safeStringPref(dict, @"openaiApiKey", nil);

        NSString *model = safeStringPref(dict, @"geminiModel", @"model");
        gModel = normalizeModelId(model);

        NSString *gptModel = safeStringPref(dict, @"openaiModel", @"chatgptModel");
        gChatGPTModel = (gptModel.length > 0) ? gptModel : @"gpt-4o-mini";

        NSString *localUrl = safeStringPref(dict, @"localURL", @"localServerUrl");
        if (localUrl.length == 0) {
            localUrl = @"http://127.0.0.1:8080/v1/chat/completions";
        } else if ([localUrl hasPrefix:@"https://127.0.0.1"] || [localUrl hasPrefix:@"https://localhost"]) {
            localUrl = [@"http://" stringByAppendingString:[localUrl substringFromIndex:8]];
        }
        gLocalServerUrl = localUrl;

        NSString *lModel = safeStringPref(dict, @"localModelId", @"localModel");
        gLocalModel = (lModel.length > 0) ? lModel : @"local";

        NSString *think = safeStringPref(dict, @"geminiThinking", @"thinkingLevel");
        gThinkingLevel = (think.length > 0) ? think : @"low";

        gVoiceId = safeStringPref(dict, @"voiceIdentifier", @"voiceId");

        NSString *sysPrompt = safeStringPref(dict, @"systemPrompt", nil);
        if (sysPrompt.length > 0) gSystemPrompt = sysPrompt;
    } @catch (NSException *e) {}
}

static void prefsChangedCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    loadPreferences();
}

// -----------------------------------------------------------------------------
// Speech & Frosted Bottom Box UI
// -----------------------------------------------------------------------------

static void speakTextIfEnabled(NSString *text) {
    if (!gSpeakResponse || text.length == 0) return;

    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gSynthesizer) {
            gSynthesizer = [[AVSpeechSynthesizer alloc] init];
        }
        if (gSynthesizer.isSpeaking) {
            [gSynthesizer stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
        }
        AVSpeechUtterance *utterance = [AVSpeechUtterance speechUtteranceWithString:text];
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate;

        if ([gVoiceId isEqualToString:@"preset:voice1"]) {
            utterance.pitchMultiplier = 1.15;
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.03;
        } else if ([gVoiceId isEqualToString:@"preset:voice2"]) {
            utterance.pitchMultiplier = 0.85;
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.96;
        } else if ([gVoiceId isEqualToString:@"preset:voice3"]) {
            utterance.pitchMultiplier = 1.0;
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.12;
        } else if (gVoiceId.length > 0) {
            AVSpeechSynthesisVoice *customVoice = [AVSpeechSynthesisVoice voiceWithIdentifier:gVoiceId];
            if (customVoice) utterance.voice = customVoice;
        }

        [gSynthesizer speakUtterance:utterance];
    });
}

static UIView *findHostViewForSiriBox(void) {
    if (gActiveSiriVC && gActiveSiriVC.view.window) {
        return gActiveSiriVC.view;
    }
    UIWindow *bestWindow = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                if (!window.hidden && window.alpha > 0.0) {
                    if (!bestWindow || window.windowLevel >= bestWindow.windowLevel) {
                        bestWindow = window;
                    }
                }
            }
        }
    }
    return bestWindow;
}

static void removeSiriAIBottomBox(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gActiveSiriVC && gActiveSiriVC.view) {
            [[gActiveSiriVC.view viewWithTag:kSiriAIBoxTag] removeFromSuperview];
        }
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                    [[window viewWithTag:kSiriAIBoxTag] removeFromSuperview];
                }
            }
        }
    });
}

static void showSiriAIBottomBox(NSString *queryText, NSString *replyText) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *hostView = findHostViewForSiriBox();
        if (!hostView) return;

        [[hostView viewWithTag:kSiriAIBoxTag] removeFromSuperview];

        UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial];
        UIVisualEffectView *box = [[UIVisualEffectView alloc] initWithEffect:blur];
        box.tag = kSiriAIBoxTag;
        box.translatesAutoresizingMaskIntoConstraints = NO;
        box.layer.cornerRadius = 22.0;
        box.layer.masksToBounds = YES;
        box.alpha = 0.0;

        UIStackView *stack = [[UIStackView alloc] init];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 6.0;
        stack.translatesAutoresizingMaskIntoConstraints = NO;

        if (queryText.length > 0) {
            UILabel *queryLabel = [[UILabel alloc] init];
            queryLabel.text = queryText;
            queryLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
            queryLabel.textColor = [UIColor systemBlueColor];
            queryLabel.numberOfLines = 2;
            [stack addArrangedSubview:queryLabel];
        }

        UIScrollView *scrollView = [[UIScrollView alloc] init];
        scrollView.translatesAutoresizingMaskIntoConstraints = NO;
        scrollView.showsVerticalScrollIndicator = YES;

        UILabel *replyLabel = [[UILabel alloc] init];
        replyLabel.translatesAutoresizingMaskIntoConstraints = NO;
        replyLabel.text = replyText;
        replyLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
        replyLabel.textColor = [UIColor labelColor];
        replyLabel.numberOfLines = 0;

        [scrollView addSubview:replyLabel];
        [NSLayoutConstraint activateConstraints:@[
            [replyLabel.topAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.topAnchor],
            [replyLabel.bottomAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.bottomAnchor],
            [replyLabel.leadingAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.leadingAnchor],
            [replyLabel.trailingAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.trailingAnchor],
            [replyLabel.widthAnchor constraintEqualToAnchor:scrollView.frameLayoutGuide.widthAnchor]
        ]];

        NSLayoutConstraint *heightConstraint = [scrollView.heightAnchor constraintEqualToAnchor:replyLabel.heightAnchor];
        heightConstraint.priority = UILayoutPriorityDefaultHigh;
        NSLayoutConstraint *maxHeightConstraint = [scrollView.heightAnchor constraintLessThanOrEqualToConstant:220.0];
        [NSLayoutConstraint activateConstraints:@[heightConstraint, maxHeightConstraint]];

        [stack addArrangedSubview:scrollView];
        [box.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:box.contentView.topAnchor constant:14.0],
            [stack.bottomAnchor constraintEqualToAnchor:box.contentView.bottomAnchor constant:-14.0],
            [stack.leadingAnchor constraintEqualToAnchor:box.contentView.leadingAnchor constant:16.0],
            [stack.trailingAnchor constraintEqualToAnchor:box.contentView.trailingAnchor constant:-16.0]
        ]];

        [hostView addSubview:box];
        [hostView bringSubviewToFront:box];
        [NSLayoutConstraint activateConstraints:@[
            [box.leadingAnchor constraintEqualToAnchor:hostView.leadingAnchor constant:16.0],
            [box.trailingAnchor constraintEqualToAnchor:hostView.trailingAnchor constant:-16.0],
            [box.bottomAnchor constraintEqualToAnchor:hostView.safeAreaLayoutGuide.bottomAnchor constant:-96.0]
        ]];

        [UIView animateWithDuration:0.22 animations:^{
            box.alpha = 1.0;
        }];
    });
}

// -----------------------------------------------------------------------------
// AI Clients (Gemini, ChatGPT, Local AI with Gemma 3 & A10 fixes)
// -----------------------------------------------------------------------------

static void queryGeminiWithPrompt(NSString *prompt, void (^completion)(NSString * _Nullable reply, NSError * _Nullable error)) {
    if (gAPIKey.length == 0) {
        if (completion) completion(@"Please set your Gemini API Key in Settings > SiriAI.", nil);
        return;
    }

    NSString *urlString = [NSString stringWithFormat:@"https://generativelanguage.googleapis.com/v1beta/models/%@:generateContent", gModel];
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        if (completion) completion(@"Invalid Gemini model name configured in Settings.", nil);
        return;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 90.0;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:gAPIKey forHTTPHeaderField:@"x-goog-api-key"];

    NSString *thinkLevel = resolvedGeminiThinkingLevel(gModel, gThinkingLevel);
    NSDictionary *body = @{
        @"systemInstruction": @{ @"parts": @[@{ @"text": gSystemPrompt }] },
        @"generationConfig": @{ @"thinkingConfig": @{ @"thinkingLevel": thinkLevel } },
        @"contents": @[ @{ @"role": @"user", @"parts": @[@{ @"text": prompt ?: @"" }] } ]
    };

    NSError *jsonError = nil;
    NSData *bodyData = [NSJSONSerialization dataWithJSONObject:body options:0 error:&jsonError];
    if (jsonError || !bodyData) { if (completion) completion(nil, jsonError); return; }
    request.HTTPBody = bodyData;

    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error) {
            if (completion) completion([NSString stringWithFormat:@"Gemini request failed: %@", error.localizedDescription], error);
            return;
        }
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![json isKindOfClass:[NSDictionary class]]) {
            if (completion) completion(@"Failed to parse Gemini response.", nil);
            return;
        }
        NSDictionary *apiError = json[@"error"];
        if ([apiError isKindOfClass:[NSDictionary class]]) {
            NSString *msg = apiError[@"message"] ?: @"Unknown API error";
            if (completion) completion([NSString stringWithFormat:@"Gemini API error: %@", msg], nil);
            return;
        }
        NSArray *candidates = json[@"candidates"];
        NSArray *parts = [candidates firstObject][@"content"][@"parts"];
        NSMutableString *fullText = [NSMutableString string];
        for (NSDictionary *part in parts) {
            if ([part[@"text"] isKindOfClass:[NSString class]]) [fullText appendString:part[@"text"]];
        }
        NSString *result = [fullText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (result.length == 0) result = @"Gemini returned an empty response.";
        if (completion) completion(result, nil);
    }] resume];
}

static void queryOpenAICompatible(NSURL *url, NSString *apiKey, NSString *model, NSString *prompt, NSString *label, BOOL isLocal, void (^completion)(NSString * _Nullable reply, NSError * _Nullable error)) {
    if (!url) {
        if (completion) completion([NSString stringWithFormat:@"Invalid %@ server URL.", label], nil);
        return;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 90.0;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    if (apiKey.length > 0) {
        [request setValue:[NSString stringWithFormat:@"Bearer %@", apiKey] forHTTPHeaderField:@"Authorization"];
    }

    NSMutableArray *messages = [NSMutableArray array];
    if (!isLocal) {
        [messages addObject:@{ @"role": @"system", @"content": gSystemPrompt }];
    }
    [messages addObject:@{ @"role": @"user", @"content": prompt ?: @"" }];

    NSMutableDictionary *body = [@{
        @"model": model ?: @"local",
        @"messages": messages
    } mutableCopy];
    if (isLocal && isA10OrOlder()) {
        body[@"max_tokens"] = @80;
    }

    NSError *jsonError = nil;
    NSData *bodyData = [NSJSONSerialization dataWithJSONObject:body options:0 error:&jsonError];
    if (jsonError || !bodyData) { if (completion) completion(nil, jsonError); return; }
    request.HTTPBody = bodyData;

    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger code = [(NSHTTPURLResponse *)response statusCode];
        if (error) {
            if (completion) completion([NSString stringWithFormat:@"%@ request failed: %@", label, error.localizedDescription], error);
            return;
        }
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![json isKindOfClass:[NSDictionary class]]) {
            if (completion) completion([NSString stringWithFormat:@"Empty reply (HTTP %ld)", (long)code], nil);
            return;
        }
        NSDictionary *apiError = json[@"error"];
        if ([apiError isKindOfClass:[NSDictionary class]]) {
            NSString *msg = apiError[@"message"] ?: @"Unknown error";
            if (completion) completion([NSString stringWithFormat:@"%@ (HTTP %ld): %@", label, (long)code, msg], nil);
            return;
        }
        NSArray *choices = json[@"choices"];
        NSString *content = [choices firstObject][@"message"][@"content"];
        NSString *result = [content isKindOfClass:[NSString class]]
            ? [content stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            : @"";
        if (result.length == 0) result = [NSString stringWithFormat:@"Empty reply (HTTP %ld)", (long)code];
        if (completion) completion(result, nil);
    }] resume];
}

static void queryAIWithPrompt(NSString *prompt, void (^completion)(NSString * _Nullable reply, NSError * _Nullable error)) {
    BOOL shouldLocal = gUseLocalAI || [gProvider isEqualToString:@"local"] || !hasInternetConnection();
    if (shouldLocal) {
        if (!isA10OrNewer()) {
            if (completion) completion(@"Local AI (beta) requires A10 or newer.", nil);
            return;
        }
        queryOpenAICompatible([NSURL URLWithString:gLocalServerUrl], @"", gLocalModel, prompt, @"Local AI (beta)", YES, completion);
        return;
    }

    if ([gProvider isEqualToString:@"chatgpt"] || [gProvider isEqualToString:@"openai"]) {
        if (gOpenAIAPIKey.length == 0) {
            if (completion) completion(@"Please set your paid OpenAI API key in Settings > SiriAI.", nil);
            return;
        }
        queryOpenAICompatible([NSURL URLWithString:@"https://api.openai.com/v1/chat/completions"], gOpenAIAPIKey, gChatGPTModel, prompt, @"ChatGPT (beta)", NO, completion);
        return;
    }

    queryGeminiWithPrompt(prompt, completion);
}

static BOOL shouldHandleQuery(NSString *query) {
    if (!gEnabled || !gAlwaysUseGemini) return NO;
    if (!query || query.length == 0) return NO;
    if (gLastHandledQuery && [gLastHandledQuery isEqualToString:query] && gLastHandledDate) {
        if ([[NSDate date] timeIntervalSinceDate:gLastHandledDate] < 3.0) return NO;
    }
    gLastHandledQuery = [query copy];
    gLastHandledDate = [NSDate date];
    return YES;
}

static void dispatchAIQuery(NSString *query) {
    if (!shouldHandleQuery(query)) return;
    removeSiriAIBottomBox();
    gActiveQueryId++;
    NSUInteger queryId = gActiveQueryId;

    queryAIWithPrompt(query, ^(NSString *reply, NSError *error) {
        if (queryId != gActiveQueryId || !reply) return;
        speakTextIfEnabled(reply);
        showSiriAIBottomBox(query, reply);
    });
}

static NSString *extractTextFromSpeechPhrases(NSArray *phrases) {
    if (![phrases isKindOfClass:[NSArray class]] || phrases.count == 0) return nil;
    NSMutableArray *parts = [NSMutableArray array];
    for (id phrase in phrases) {
        id best = nil;
        if ([phrase respondsToSelector:@selector(bestInterpretation)]) {
            best = [phrase valueForKey:@"bestInterpretation"];
        } else if ([phrase respondsToSelector:@selector(interpretations)]) {
            best = [[phrase valueForKey:@"interpretations"] firstObject];
        }
        if ([best respondsToSelector:@selector(text)]) {
            NSString *t = [best valueForKey:@"text"];
            if ([t isKindOfClass:[NSString class]] && t.length > 0) {
                [parts addObject:t];
                continue;
            }
        }
        if ([best respondsToSelector:@selector(tokens)]) {
            NSArray *tokens = [best valueForKey:@"tokens"];
            NSMutableArray *tokenStrings = [NSMutableArray array];
            for (id tok in tokens) {
                if ([tok respondsToSelector:@selector(text)]) {
                    NSString *tt = [tok valueForKey:@"text"];
                    if ([tt isKindOfClass:[NSString class]] && tt.length > 0) [tokenStrings addObject:tt];
                }
            }
            if (tokenStrings.count > 0) [parts addObject:[tokenStrings componentsJoinedByString:@" "]];
        }
    }
    NSString *joined = [[parts componentsJoinedByString:@" "] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return joined.length > 0 ? joined : nil;
}

// -----------------------------------------------------------------------------
// Offline Orb + Chat Overlay (Double-Tap Status Bar Anywhere)
// -----------------------------------------------------------------------------

@interface SiriAIOverlayController : UIViewController <UITextFieldDelegate>
@property (nonatomic, strong) UILabel *replyLabel;
@property (nonatomic, strong) UITextField *inputField;
@end

@implementation SiriAIOverlayController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.65];

    CGFloat w = self.view.bounds.size.width;
    UIView *orb = [[UIView alloc] initWithFrame:CGRectMake((w - 88) / 2.0, 110, 88, 88)];
    orb.layer.cornerRadius = 44;
    orb.backgroundColor = [UIColor systemIndigoColor];
    orb.layer.shadowColor = [UIColor systemCyanColor].CGColor;
    orb.layer.shadowRadius = 24;
    orb.layer.shadowOpacity = 0.9;
    orb.layer.shadowOffset = CGSizeZero;
    [self.view addSubview:orb];

    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    pulse.fromValue = @(0.92);
    pulse.toValue = @(1.08);
    pulse.duration = 1.3;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    [orb.layer addAnimation:pulse forKey:@"pulse"];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.frame = CGRectMake(w - 76, 52, 60, 34);
    [closeBtn setTitle:@"Close" forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [closeBtn addTarget:self action:@selector(dismissSelf) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:closeBtn];

    self.replyLabel = [[UILabel alloc] initWithFrame:CGRectMake(24, 218, w - 48, 220)];
    self.replyLabel.numberOfLines = 0;
    self.replyLabel.textAlignment = NSTextAlignmentCenter;
    self.replyLabel.textColor = [UIColor whiteColor];
    self.replyLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
    BOOL online = !gUseLocalAI && hasInternetConnection();
    self.replyLabel.text = online ? @"SiriAI Online Ready" : @"SiriAI Offline (Local AI) Ready";
    [self.view addSubview:self.replyLabel];

    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
    UIVisualEffectView *pill = [[UIVisualEffectView alloc] initWithEffect:blur];
    pill.frame = CGRectMake(16, self.view.bounds.size.height - 120, w - 32, 52);
    pill.layer.cornerRadius = 26;
    pill.clipsToBounds = YES;
    pill.layer.borderWidth = 1.0;
    pill.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.28].CGColor;
    [self.view addSubview:pill];

    self.inputField = [[UITextField alloc] initWithFrame:CGRectMake(18, 4, pill.bounds.size.width - 96, 44)];
    self.inputField.textColor = [UIColor whiteColor];
    self.inputField.attributedPlaceholder = [[NSAttributedString alloc] initWithString:@"Ask SiriAI..." attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.55]}];
    self.inputField.delegate = self;
    self.inputField.returnKeyType = UIReturnKeySend;
    [pill.contentView addSubview:self.inputField];

    UIButton *send = [UIButton buttonWithType:UIButtonTypeSystem];
    send.frame = CGRectMake(pill.bounds.size.width - 74, 4, 62, 44);
    [send setTitle:@"Send" forState:UIControlStateNormal];
    [send setTitleColor:[UIColor systemCyanColor] forState:UIControlStateNormal];
    send.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    [send addTarget:self action:@selector(sendPrompt) forControlEvents:UIControlEventTouchUpInside];
    [pill.contentView addSubview:send];
}

- (void)dismissSelf {
    [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [self sendPrompt];
    return YES;
}

- (void)sendPrompt {
    NSString *prompt = [self.inputField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (prompt.length == 0) return;
    [self.inputField resignFirstResponder];
    self.inputField.text = @"";
    self.replyLabel.text = @"Thinking...";

    __weak typeof(self) weakSelf = self;
    queryAIWithPrompt(prompt, ^(NSString *reply, NSError *error) {
        if (!reply) return;
        speakTextIfEnabled(reply);
        dispatch_async(dispatch_get_main_queue(), ^{
            weakSelf.replyLabel.text = reply;
        });
    });
}

@end

static void SiriAIPresentOverlay(void) {
    loadPreferences();
    if (!gEnabled) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *win = nil;
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                    if (w.isKeyWindow) { win = w; break; }
                }
            }
        }
        UIViewController *top = win.rootViewController;
        while (top.presentedViewController) top = top.presentedViewController;
        if (!top || [top isKindOfClass:[SiriAIOverlayController class]]) return;
        SiriAIOverlayController *vc = [[SiriAIOverlayController alloc] init];
        vc.modalPresentationStyle = UIModalPresentationOverFullScreen;
        [top presentViewController:vc animated:YES completion:nil];
    });
}

// -----------------------------------------------------------------------------
// Hooks (iOS 15.0 - 16.x Compact & Classic Siri + Status Bar Double-Tap)
// -----------------------------------------------------------------------------

%group SiriAIHooks

%hook UIStatusBarWindow
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    %orig;
    if ([touches anyObject].tapCount == 2) {
        SiriAIPresentOverlay();
    }
}
%end

%hook AFUISiriCompactViewController
- (void)viewDidAppear:(BOOL)animated { %orig; gActiveSiriVC = self; }
- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    gActiveQueryId++;
    removeSiriAIBottomBox();
    if (gSynthesizer && gSynthesizer.isSpeaking) [gSynthesizer stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
}
- (void)siriSession:(id)session didRecognizeSpeechPhrases:(NSArray *)phrases correctionIdentifier:(id)identifier {
    %orig;
    NSString *text = extractTextFromSpeechPhrases(phrases);
    if (text) dispatchAIQuery(text);
}
%end

%hook AFUISiriViewController
- (void)viewDidAppear:(BOOL)animated { %orig; gActiveSiriVC = self; }
- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    gActiveQueryId++;
    removeSiriAIBottomBox();
    if (gSynthesizer && gSynthesizer.isSpeaking) [gSynthesizer stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
}
- (void)siriSession:(id)session didRecognizeSpeechPhrases:(NSArray *)phrases correctionIdentifier:(id)identifier {
    %orig;
    NSString *text = extractTextFromSpeechPhrases(phrases);
    if (text) dispatchAIQuery(text);
}
%end

%hook AFUISiriSession
- (void)speechRecognized:(id)speech {
    %orig;
    if ([speech respondsToSelector:@selector(phrases)]) {
        NSString *text = extractTextFromSpeechPhrases([speech valueForKey:@"phrases"]);
        if (text) dispatchAIQuery(text);
    }
}
%end

%hook AFRequestInfo
- (void)setText:(NSString *)text { %orig; dispatchAIQuery(text); }
%end

%hook SAUIUserUtteranceView
- (void)setText:(NSString *)text { %orig; dispatchAIQuery(text); }
%end

%hook SAUIAssistantUtteranceView
- (void)setText:(NSString *)text {
    if (gEnabled && gAlwaysUseGemini) { %orig(@""); return; }
    %orig;
}
- (void)setSpeakableText:(NSString *)speakableText {
    if (gEnabled && gAlwaysUseGemini) { %orig(@""); return; }
    %orig;
}
%end

%hook SAUIAddViews
- (void)setViews:(NSArray *)views {
    if (gEnabled && gAlwaysUseGemini && [views isKindOfClass:[NSArray class]]) {
        NSMutableArray *filtered = [NSMutableArray array];
        for (id item in views) {
            if ([item isKindOfClass:NSClassFromString(@"SAUIUserUtteranceView")]) {
                if ([item respondsToSelector:@selector(text)]) {
                    NSString *userText = [item valueForKey:@"text"];
                    if ([userText isKindOfClass:[NSString class]] && userText.length > 0) dispatchAIQuery(userText);
                }
            } else if ([item isKindOfClass:NSClassFromString(@"SAUIAssistantUtteranceView")]) {
                [item setValue:@"" forKey:@"text"];
                [item setValue:@"" forKey:@"speakableText"];
                [filtered addObject:item];
            }
        }
        %orig(filtered);
        return;
    }
    %orig;
}
%end

%hook SiriSharedUICompactConversationView
- (void)layoutSubviews { %orig; if (gEnabled && gAlwaysUseGemini) self.hidden = YES; }
%end

%hook SiriSharedUICompactAdditionalContentView
- (void)layoutSubviews { %orig; if (gEnabled && gAlwaysUseGemini) self.hidden = YES; }
%end

%hook SiriSharedUICompactUserUtteranceView
- (void)layoutSubviews { %orig; if (gEnabled && gAlwaysUseGemini) self.hidden = YES; }
%end

%hook SiriUIContentPlatterView
- (void)layoutSubviews { %orig; if (gEnabled && gAlwaysUseGemini) self.hidden = YES; }
%end

%end

%ctor {
    loadPreferences();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        prefsChangedCallback,
        CFSTR(kPrefsChangedNotification1),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately
    );
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        prefsChangedCallback,
        CFSTR(kPrefsChangedNotification2),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately
    );
    %init(SiriAIHooks);
}
