#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <sys/utsname.h>
#import <notify.h>

#define kPrefsSuite @"com.terenceethan33.siriai"
#define kPrefsChangedNotification "com.terenceethan33.siriai/prefsChanged"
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
static NSString *gModel = @"gemini-3.5-flash-lite";
static NSString *gChatGPTModel = @"gpt-5-mini";
static NSString *gLocalServerUrl = @"http://127.0.0.1:8080/v1/chat/completions";
static NSString *gLocalModel = @"gemma-3-1b-it-Q4_K_M.gguf";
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
    return [NSString stringWithCString:systemInfo.machine encoding:NSUTF8StringEncoding];
}

static BOOL isA11Device(NSString *machine) {
    NSSet *a11Models = [NSSet setWithObjects:
        @"iPhone10,1", @"iPhone10,4",
        @"iPhone10,2", @"iPhone10,5",
        @"iPhone10,3", @"iPhone10,6",
        nil];
    return [a11Models containsObject:machine];
}

static NSString *normalizeModelId(NSString *rawModel) {
    if (!rawModel || rawModel.length == 0) return @"gemini-3.5-flash-lite";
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
        @"gemini-3.1-flash-lite": @"gemini-3.1-flash-lite"
    };

    NSString *mapped = geminiLibraryMap[trimmed];
    return mapped ? mapped : trimmed;
}

static BOOL isModelBlocked(NSString *modelId) {
    if (!modelId || modelId.length == 0) return YES;
    NSString *lower = [modelId lowercaseString];

    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:@"^gemini-([0-9]+)(?:\\.([0-9]+))?" options:0 error:nil];
    NSTextCheckingResult *match = [regex firstMatchInString:lower options:0 range:NSMakeRange(0, lower.length)];
    if (!match) return YES;

    NSInteger major = [[lower substringWithRange:[match rangeAtIndex:1]] integerValue];
    return (major < 3);
}

static NSString *resolvedGeminiThinkingLevel(NSString *modelId, NSString *prefLevel) {
    NSString *lvl = [prefLevel lowercaseString] ?: @"low";
    BOOL isGemini4 = [[modelId lowercaseString] hasPrefix:@"gemini-4"];
    if ([lvl isEqualToString:@"off"]) {
        return isGemini4 ? @"LOW" : @"MINIMAL";
    }
    if ([lvl isEqualToString:@"medium"]) return @"MEDIUM";
    if ([lvl isEqualToString:@"high"]) return @"HIGH";
    return @"LOW";
}

static void loadPreferences(void) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsSuite);
    NSUserDefaults *prefs = [[NSUserDefaults alloc] initWithSuiteName:kPrefsSuite];

    id enabledVal = [prefs objectForKey:@"enabled"];
    gEnabled = enabledVal ? [enabledVal boolValue] : YES;

    id alwaysVal = [prefs objectForKey:@"alwaysUseGemini"];
    if (!alwaysVal) alwaysVal = [prefs objectForKey:@"alwaysAskGemini"];
    gAlwaysUseGemini = alwaysVal ? [alwaysVal boolValue] : YES;

    id speakVal = [prefs objectForKey:@"speakResponse"];
    gSpeakResponse = speakVal ? [speakVal boolValue] : YES;

    id localVal = [prefs objectForKey:@"useLocalAI"];
    gUseLocalAI = localVal ? [localVal boolValue] : NO;

    NSString *prov = [prefs stringForKey:@"provider"];
    gProvider = (prov && prov.length > 0) ? prov : @"gemini";

    NSString *key = [prefs stringForKey:@"apiKey"];
    gAPIKey = key ? [key stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";

    NSString *oaiKey = [prefs stringForKey:@"openaiApiKey"];
    gOpenAIAPIKey = oaiKey ? [oaiKey stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";

    NSString *model = [prefs stringForKey:@"model"];
    gModel = normalizeModelId(model);

    NSString *gptModel = [prefs stringForKey:@"chatgptModel"];
    gChatGPTModel = (gptModel && gptModel.length > 0) ? gptModel : @"gpt-5-mini";

    NSString *localUrl = [prefs stringForKey:@"localServerUrl"];
    localUrl = localUrl ? [localUrl stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
    gLocalServerUrl = (localUrl.length > 0) ? localUrl : @"http://127.0.0.1:8080/v1/chat/completions";

    NSString *lModel = [prefs stringForKey:@"localModel"];
    gLocalModel = (lModel && lModel.length > 0) ? lModel : @"gemma-3-1b-it-Q4_K_M.gguf";

    NSString *think = [prefs stringForKey:@"thinkingLevel"];
    gThinkingLevel = (think && think.length > 0) ? think : @"low";

    NSString *voice = [prefs stringForKey:@"voiceId"];
    gVoiceId = voice ?: @"";

    NSString *sysPrompt = [prefs stringForKey:@"systemPrompt"];
    if (sysPrompt && sysPrompt.length > 0) {
        gSystemPrompt = sysPrompt;
    }
}

static void prefsChangedCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    loadPreferences();
}

// -----------------------------------------------------------------------------
// Speech & Bottom Box UI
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
            if (customVoice) {
                utterance.voice = customVoice;
            }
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
// AI Clients (Gemini, ChatGPT, Local AI)
// -----------------------------------------------------------------------------

static void queryGeminiWithPrompt(NSString *prompt, void (^completion)(NSString * _Nullable reply, NSError * _Nullable error)) {
    if (isModelBlocked(gModel)) {
        if (completion) {
            completion([NSString stringWithFormat:@"Blocked model: %@. Select Gemini 3.x or 4.x in Settings > SiriAI.", gModel], nil);
        }
        return;
    }

    if (gAPIKey.length == 0) {
        if (completion) {
            completion(@"Please set your Gemini API key in Settings > SiriAI.", nil);
        }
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
        @"systemInstruction": @{
            @"parts": @[@{ @"text": gSystemPrompt }]
        },
        @"generationConfig": @{
            @"thinkingConfig": @{
                @"thinkingLevel": thinkLevel
            }
        },
        @"contents": @[
            @{
                @"role": @"user",
                @"parts": @[@{ @"text": prompt ?: @"" }]
            }
        ]
    };

    NSError *jsonError = nil;
    NSData *bodyData = [NSJSONSerialization dataWithJSONObject:body options:0 error:&jsonError];
    if (jsonError || !bodyData) {
        if (completion) completion(nil, jsonError);
        return;
    }
    request.HTTPBody = bodyData;

    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error) {
            if (completion) completion([NSString stringWithFormat:@"Gemini request failed: %@", error.localizedDescription], error);
            return;
        }

        NSError *parseError = nil;
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&parseError];
        if (parseError || ![json isKindOfClass:[NSDictionary class]]) {
            if (completion) completion(@"Failed to parse Gemini response.", parseError);
            return;
        }

        NSDictionary *apiError = json[@"error"];
        if ([apiError isKindOfClass:[NSDictionary class]]) {
            NSString *msg = apiError[@"message"] ?: @"Unknown API error";
            if (completion) completion([NSString stringWithFormat:@"Gemini API error: %@", msg], nil);
            return;
        }

        NSArray *candidates = json[@"candidates"];
        NSDictionary *firstCandidate = [candidates firstObject];
        NSDictionary *content = firstCandidate[@"content"];
        NSArray *parts = content[@"parts"];
        NSMutableString *fullText = [NSMutableString string];
        for (NSDictionary *part in parts) {
            NSString *t = part[@"text"];
            if ([t isKindOfClass:[NSString class]]) {
                [fullText appendString:t];
            }
        }

        NSString *result = [fullText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (result.length == 0) result = @"Gemini returned an empty response.";
        if (completion) completion(result, nil);
    }];
    [task resume];
}

static void queryOpenAICompatible(NSURL *url, NSString *apiKey, NSString *model, NSString *prompt, NSString *label, void (^completion)(NSString * _Nullable reply, NSError * _Nullable error)) {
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

    NSDictionary *body = @{
        @"model": model ?: @"gpt-5-mini",
        @"messages": @[
            @{ @"role": @"system", @"content": gSystemPrompt },
            @{ @"role": @"user", @"content": prompt ?: @"" }
        ]
    };

    NSError *jsonError = nil;
    NSData *bodyData = [NSJSONSerialization dataWithJSONObject:body options:0 error:&jsonError];
    if (jsonError || !bodyData) {
        if (completion) completion(nil, jsonError);
        return;
    }
    request.HTTPBody = bodyData;

    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error) {
            if (completion) completion([NSString stringWithFormat:@"%@ request failed: %@", label, error.localizedDescription], error);
            return;
        }

        NSError *parseError = nil;
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&parseError];
        if (parseError || ![json isKindOfClass:[NSDictionary class]]) {
            if (completion) completion([NSString stringWithFormat:@"Failed to parse %@ response.", label], parseError);
            return;
        }

        NSDictionary *apiError = json[@"error"];
        if ([apiError isKindOfClass:[NSDictionary class]]) {
            NSString *msg = apiError[@"message"] ?: @"Unknown API error";
            if (completion) completion([NSString stringWithFormat:@"%@ error: %@", label, msg], nil);
            return;
        }

        NSArray *choices = json[@"choices"];
        NSDictionary *firstChoice = [choices firstObject];
        NSDictionary *message = firstChoice[@"message"];
        NSString *content = message[@"content"];
        NSString *result = [content isKindOfClass:[NSString class]]
            ? [content stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            : @"";
        if (result.length == 0) result = [NSString stringWithFormat:@"%@ returned an empty response.", label];
        if (completion) completion(result, nil);
    }];
    [task resume];
}

static void queryAIWithPrompt(NSString *prompt, void (^completion)(NSString * _Nullable reply, NSError * _Nullable error)) {
    if (gUseLocalAI || [gProvider isEqualToString:@"local"]) {
        NSString *machine = deviceHardwareModel();
        if (!isA11Device(machine)) {
            if (completion) {
                completion([NSString stringWithFormat:@"Local AI (beta) requires an A11 iPhone (iPhone 8 / 8 Plus / X) for the Neural Engine. Detected: %@. A10 support coming soon.", machine], nil);
            }
            return;
        }
        queryOpenAICompatible([NSURL URLWithString:gLocalServerUrl], @"", gLocalModel, prompt, @"Local AI (beta)", completion);
        return;
    }

    if ([gProvider isEqualToString:@"chatgpt"]) {
        if (gOpenAIAPIKey.length == 0) {
            if (completion) completion(@"Please set your paid OpenAI API key in Settings > SiriAI.", nil);
            return;
        }
        queryOpenAICompatible([NSURL URLWithString:@"https://api.openai.com/v1/chat/completions"], gOpenAIAPIKey, gChatGPTModel, prompt, @"ChatGPT (beta)", completion);
        return;
    }

    queryGeminiWithPrompt(prompt, completion);
}

static BOOL shouldHandleQuery(NSString *query) {
    if (!gEnabled || !gAlwaysUseGemini) return NO;
    if (!query || query.length == 0) return NO;

    if (gLastHandledQuery && [gLastHandledQuery isEqualToString:query] && gLastHandledDate) {
        if ([[NSDate date] timeIntervalSinceDate:gLastHandledDate] < 3.0) {
            return NO;
        }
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
            NSArray *interps = [phrase valueForKey:@"interpretations"];
            best = [interps firstObject];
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
                    if ([tt isKindOfClass:[NSString class]] && tt.length > 0) {
                        [tokenStrings addObject:tt];
                    }
                }
            }
            if (tokenStrings.count > 0) {
                [parts addObject:[tokenStrings componentsJoinedByString:@" "]];
            }
        }
    }
    NSString *joined = [[parts componentsJoinedByString:@" "] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return joined.length > 0 ? joined : nil;
}

// -----------------------------------------------------------------------------
// Siri Hooks (iOS 15.0 - 16.0 Compact & Classic Siri)
// -----------------------------------------------------------------------------

%group SiriAIHooks

%hook AFUISiriCompactViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    gActiveSiriVC = self;
}

- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    gActiveQueryId++;
    removeSiriAIBottomBox();
    if (gSynthesizer && gSynthesizer.isSpeaking) {
        [gSynthesizer stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    }
}

- (void)siriSession:(id)session didRecognizeSpeechPhrases:(NSArray *)phrases correctionIdentifier:(id)identifier {
    %orig;
    NSString *text = extractTextFromSpeechPhrases(phrases);
    if (text) dispatchAIQuery(text);
}

%end

%hook AFUISiriViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    gActiveSiriVC = self;
}

- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    gActiveQueryId++;
    removeSiriAIBottomBox();
    if (gSynthesizer && gSynthesizer.isSpeaking) {
        [gSynthesizer stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    }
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
        NSArray *phrases = [speech valueForKey:@"phrases"];
        NSString *text = extractTextFromSpeechPhrases(phrases);
        if (text) dispatchAIQuery(text);
    }
}

%end

%hook AFRequestInfo

- (void)setText:(NSString *)text {
    %orig;
    dispatchAIQuery(text);
}

%end

%hook SAUIUserUtteranceView

- (void)setText:(NSString *)text {
    %orig;
    dispatchAIQuery(text);
}

%end

%hook SAUIAssistantUtteranceView

- (void)setText:(NSString *)text {
    if (gEnabled && gAlwaysUseGemini) {
        %orig(@"");
        return;
    }
    %orig;
}

- (void)setSpeakableText:(NSString *)speakableText {
    if (gEnabled && gAlwaysUseGemini) {
        %orig(@"");
        return;
    }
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
                    if ([userText isKindOfClass:[NSString class]] && userText.length > 0) {
                        dispatchAIQuery(userText);
                    }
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

- (void)layoutSubviews {
    %orig;
    if (gEnabled && gAlwaysUseGemini) {
        self.hidden = YES;
    }
}

%end

%hook SiriSharedUICompactAdditionalContentView

- (void)layoutSubviews {
    %orig;
    if (gEnabled && gAlwaysUseGemini) {
        self.hidden = YES;
    }
}

%end

%hook SiriSharedUICompactUserUtteranceView

- (void)layoutSubviews {
    %orig;
    if (gEnabled && gAlwaysUseGemini) {
        self.hidden = YES;
    }
}

%end

%hook SiriUIContentPlatterView

- (void)layoutSubviews {
    %orig;
    if (gEnabled && gAlwaysUseGemini) {
        self.hidden = YES;
    }
}

%end

%end

%ctor {
    loadPreferences();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        prefsChangedCallback,
        CFSTR(kPrefsChangedNotification),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately
    );
    %init(SiriAIHooks);
}
