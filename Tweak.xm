#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <notify.h>

#define kPrefsSuite @"com.terenceethan33.siriai"
#define kPrefsChangedNotification "com.terenceethan33.siriai/prefsChanged"
#define kDefaultGeminiModel @"gemini-3.5-flash-lite"

// -----------------------------------------------------------------------------
// Private Siri / AssistantServices / SAObjects / SiriSharedUI Interfaces
// -----------------------------------------------------------------------------

@interface AFRequestInfo : NSObject
@property (nonatomic, copy) NSString *text;
@end

@interface AFSpeechPhrase : NSObject
- (NSString *)bestTextInterpretation;
@end

@interface AFVoiceInfo : NSObject
@property (nonatomic, copy, readonly) NSString *languageCode;
@property (nonatomic, copy, readonly) NSString *name;
@end

@interface AFPreferences : NSObject
+ (instancetype)sharedPreferences;
- (AFVoiceInfo *)outputVoice;
@end

@interface SAUIUserUtteranceView : NSObject
- (NSString *)text;
@end

@interface SiriUIUserUtteranceView : UIView
- (void)setText:(NSString *)text;
@end

@interface SiriSharedUIUserUtteranceView : UIView
- (void)setText:(NSString *)text;
@end

@interface SAUIAssistantUtteranceView : NSObject
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSString *speakableText;
@end

@interface SAUIAddViews : NSObject
@property (nonatomic, copy) NSArray *views;
@end

@interface SiriUIAssistantUtteranceView : UIView
- (void)setText:(NSString *)text;
- (NSString *)text;
@end

@interface SiriSharedUIAssistantUtteranceView : UIView
- (void)setText:(NSString *)text;
- (NSString *)text;
@end

@interface SiriSharedUICompactConversationView : UIView
@end

@interface SiriUIAceObjectViewController : UIViewController
@property (nonatomic, strong) id aceObject;
@end

@interface AFUISiriViewController : UIViewController
@end

@interface AFUISiriCompactViewController : UIViewController
@end

// -----------------------------------------------------------------------------
// Preferences & State
// -----------------------------------------------------------------------------

static BOOL gEnabled = YES;
static BOOL gAlwaysUseGemini = YES;
static BOOL gSpeakResponse = YES;
static NSString *gAPIKey = @"";
static NSString *gModel = kDefaultGeminiModel;
static NSString *gSystemPrompt = @"You are SiriAI powered by Gemini. Answer concisely in 1 to 3 clear sentences suitable for voice playback.";

static AVSpeechSynthesizer *gSynthesizer = nil;
static NSString *gLastHandledQuery = nil;
static NSDate *gLastHandledDate = nil;
static NSString *gPendingGeminiReply = nil;
static NSHashTable *gAssistantViews = nil;

static NSDictionary<NSString *, NSString *> *geminiLibraryMap(void) {
    return @{
        @"gemini 4 carbon (paid)": @"gemini-4-carbon",
        @"gemini 4 carbon": @"gemini-4-carbon",
        @"gemini 4 neon (paid)": @"gemini-4-neon",
        @"gemini 4 neon": @"gemini-4-neon",
        @"gemini 4 hydrogen": @"gemini-4-hydrogen",
        @"gemini 3.8 flash": @"gemini-3.8-flash",
        @"gemini 3.7 flash": @"gemini-3.7-flash",
        @"gemini 3.6 flash": @"gemini-3.6-flash",
        @"gemini 3.5 flash": @"gemini-3.5-flash",
        @"gemini 3.5 flash-lite": @"gemini-3.5-flash-lite",
        @"gemini 3.1 pro (paid)": @"gemini-3.1-pro-preview",
        @"gemini 3.1 pro": @"gemini-3.1-pro-preview",
        @"gemini 3.1 flash-lite": @"gemini-3.1-flash-lite",
    };
}

static NSString *normalizeModelId(NSString *rawModel) {
    if (![rawModel isKindOfClass:[NSString class]]) return kDefaultGeminiModel;
    NSString *trimmed = [[rawModel stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if (trimmed.length == 0) return kDefaultGeminiModel;

    NSDictionary<NSString *, NSString *> *map = geminiLibraryMap();
    NSString *mapped = map[trimmed];
    if (mapped.length > 0) {
        return mapped;
    }

    NSString *cleaned = [trimmed stringByReplacingOccurrencesOfString:@"(paid)" withString:@""];
    cleaned = [[cleaned stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] stringByReplacingOccurrencesOfString:@" " withString:@"-"];
    return cleaned.length > 0 ? cleaned : kDefaultGeminiModel;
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

static void loadPreferences(void) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsSuite);
    NSUserDefaults *prefs = [[NSUserDefaults alloc] initWithSuiteName:kPrefsSuite];

    id enabledVal = [prefs objectForKey:@"enabled"];
    gEnabled = enabledVal ? [enabledVal boolValue] : YES;

    id alwaysVal = [prefs objectForKey:@"alwaysAskGemini"];
    if (!alwaysVal) {
        alwaysVal = [prefs objectForKey:@"alwaysUseGemini"];
    }
    gAlwaysUseGemini = alwaysVal ? [alwaysVal boolValue] : YES;

    id speakVal = [prefs objectForKey:@"speakResponse"];
    gSpeakResponse = speakVal ? [speakVal boolValue] : YES;

    NSString *key = [prefs stringForKey:@"apiKey"];
    gAPIKey = key ? [key stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";

    NSString *model = [prefs stringForKey:@"model"];
    gModel = normalizeModelId(model);

    NSString *sysPrompt = [prefs stringForKey:@"systemPrompt"];
    if (sysPrompt && sysPrompt.length > 0) {
        gSystemPrompt = sysPrompt;
    }
}

static void prefsChangedCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    loadPreferences();
}

// -----------------------------------------------------------------------------
// Siri Box UI & Voice Playback
// -----------------------------------------------------------------------------

static NSString *firstLabelTextInView(UIView *view) {
    if ([view isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)view).text;
        if (t.length > 0) return t;
    } else if ([view isKindOfClass:[UITextView class]]) {
        NSString *t = ((UITextView *)view).text;
        if (t.length > 0) return t;
    }
    for (UIView *sub in view.subviews) {
        NSString *t = firstLabelTextInView(sub);
        if (t.length > 0) return t;
    }
    return nil;
}

static void registerAssistantView(id view) {
    if (!view) return;
    if (!gAssistantViews) {
        gAssistantViews = [NSHashTable weakObjectsHashTable];
    }
    if (![gAssistantViews containsObject:view]) {
        [gAssistantViews addObject:view];
    }
}

static void relayoutParentContainers(UIView *view) {
    UIView *sv = view.superview;
    while (sv) {
        if ([sv isKindOfClass:[UICollectionView class]]) {
            [((UICollectionView *)sv).collectionViewLayout invalidateLayout];
        }
        [sv setNeedsLayout];
        [sv layoutIfNeeded];
        sv = sv.superview;
    }
}

static void replaceThinkingLabelsInView(UIView *root, NSString *newText) {
    if (!root || newText.length == 0) return;
    if ([root isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)root;
        if ([label.text isEqualToString:@"Thinking..."] || [label.text isEqualToString:@"Processing..."] || [label.text isEqualToString:@"Asking Gemini..."]) {
            label.numberOfLines = 0;
            label.text = newText;
            [label sizeToFit];
            [label setNeedsLayout];
            [label layoutIfNeeded];
            relayoutParentContainers(label);
        }
    } else if ([root isKindOfClass:[UITextView class]]) {
        UITextView *tv = (UITextView *)root;
        if ([tv.text isEqualToString:@"Thinking..."] || [tv.text isEqualToString:@"Processing..."] || [tv.text isEqualToString:@"Asking Gemini..."]) {
            tv.text = newText;
            [tv sizeToFit];
            [tv setNeedsLayout];
            [tv layoutIfNeeded];
            relayoutParentContainers(tv);
        }
    }
    for (UIView *sub in root.subviews) {
        replaceThinkingLabelsInView(sub, newText);
    }
}

static void updateSiriBoxText(NSString *text) {
    if (!text) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gAssistantViews) {
            for (id view in [gAssistantViews allObjects]) {
                if (!view) continue;
                if ([view respondsToSelector:@selector(setText:)]) {
                    [view setText:text];
                }
                if ([view isKindOfClass:[UIView class]]) {
                    UIView *uiView = (UIView *)view;
                    replaceThinkingLabelsInView(uiView, text);
                    [uiView setNeedsLayout];
                    [uiView layoutIfNeeded];
                    relayoutParentContainers(uiView);
                }
            }
        }

        UIApplication *app = [UIApplication sharedApplication];
        for (UIScene *scene in app.connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                    replaceThinkingLabelsInView(window, text);
                }
            }
        }
        #pragma clang diagnostic push
        #pragma clang diagnostic ignored "-Wdeprecated-declarations"
        for (UIWindow *window in app.windows) {
            replaceThinkingLabelsInView(window, text);
        }
        #pragma clang diagnostic pop
    });
}

static AVSpeechSynthesisVoice *preferredSiriVoice(void) {
    Class afPrefsClass = NSClassFromString(@"AFPreferences");
    if (afPrefsClass && [afPrefsClass respondsToSelector:@selector(sharedPreferences)]) {
        id prefs = [afPrefsClass sharedPreferences];
        if (prefs && [prefs respondsToSelector:@selector(outputVoice)]) {
            id voiceInfo = [prefs outputVoice];
            if (voiceInfo) {
                NSString *voiceName = [voiceInfo respondsToSelector:@selector(name)] ? [voiceInfo name] : nil;
                NSString *langCode = [voiceInfo respondsToSelector:@selector(languageCode)] ? [voiceInfo languageCode] : nil;

                if (voiceName.length > 0) {
                    for (AVSpeechSynthesisVoice *v in [AVSpeechSynthesisVoice speechVoices]) {
                        if ([v.name caseInsensitiveCompare:voiceName] == NSOrderedSame &&
                            (!langCode || [v.language caseInsensitiveCompare:langCode] == NSOrderedSame)) {
                            return v;
                        }
                    }
                }
                if (langCode.length > 0) {
                    AVSpeechSynthesisVoice *langVoice = [AVSpeechSynthesisVoice voiceWithLanguage:langCode];
                    if (langVoice) return langVoice;
                }
            }
        }
    }
    return nil;
}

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
        AVSpeechSynthesisVoice *voice = preferredSiriVoice();
        if (voice) {
            utterance.voice = voice;
        }
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate;
        [gSynthesizer speakUtterance:utterance];
    });
}

// -----------------------------------------------------------------------------
// Gemini API Client
// -----------------------------------------------------------------------------

static void queryGeminiWithPrompt(NSString *prompt, void (^completion)(NSString * _Nullable reply, NSError * _Nullable error)) {
    if (isModelBlocked(gModel)) {
        if (completion) {
            completion([NSString stringWithFormat:@"Blocked model: %@. Please select a Gemini 3 or 4 model in Settings > SiriAI.", gModel], nil);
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
    request.timeoutInterval = 25.0;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:gAPIKey forHTTPHeaderField:@"x-goog-api-key"];

    NSDictionary *body = @{
        @"systemInstruction": @{
            @"parts": @[@{ @"text": gSystemPrompt }]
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
        if (result.length == 0) {
            result = @"Gemini returned an empty response.";
        }
        if (completion) completion(result, nil);
    }];
    [task resume];
}

static BOOL shouldHandleQuery(NSString *query) {
    if (!gEnabled || !gAlwaysUseGemini) return NO;
    if (!query) return NO;

    NSString *trimmed = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([trimmed hasSuffix:@">"]) {
        trimmed = [[trimmed substringToIndex:trimmed.length - 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    }
    if (trimmed.length == 0) return NO;
    if ([trimmed isEqualToString:@"Thinking..."]) return NO;
    if (gPendingGeminiReply && [trimmed isEqualToString:gPendingGeminiReply]) return NO;

    if (gLastHandledQuery && [gLastHandledQuery isEqualToString:trimmed] && gLastHandledDate) {
        if ([[NSDate date] timeIntervalSinceDate:gLastHandledDate] < 3.0) {
            return NO;
        }
    }
    gLastHandledQuery = [trimmed copy];
    gLastHandledDate = [NSDate date];
    return YES;
}

static void handleQuery(NSString *query) {
    if (!shouldHandleQuery(query)) return;

    gPendingGeminiReply = nil;
    updateSiriBoxText(@"Thinking...");

    queryGeminiWithPrompt(gLastHandledQuery, ^(NSString *reply, NSError *error) {
        if (!reply) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            gPendingGeminiReply = [reply copy];
            updateSiriBoxText(reply);
            speakTextIfEnabled(reply);
        });
    });
}

static void handlePhrasesArray(NSArray *phrases) {
    if (!gEnabled || !gAlwaysUseGemini || phrases.count == 0) return;
    NSMutableString *full = [NSMutableString string];
    for (id phrase in phrases) {
        if ([phrase respondsToSelector:@selector(bestTextInterpretation)]) {
            NSString *part = [phrase bestTextInterpretation];
            if (part.length > 0) {
                if (full.length > 0) [full appendString:@" "];
                [full appendString:part];
            }
        }
    }
    if (full.length > 0) {
        handleQuery(full);
    }
}

// -----------------------------------------------------------------------------
// Siri Hooks (iOS 15.0.0 - 16.0.0, including 15.8.5 - 15.8.8)
// -----------------------------------------------------------------------------

%group SiriAIHooks

%hook AFUISiriViewController

- (void)siriSession:(id)session didRecognizeSpeechPhrases:(NSArray *)phrases correctionIdentifier:(id)cid {
    %orig;
    handlePhrasesArray(phrases);
}

%end

%hook AFUISiriCompactViewController

- (void)siriSession:(id)session didRecognizeSpeechPhrases:(NSArray *)phrases correctionIdentifier:(id)cid {
    %orig;
    handlePhrasesArray(phrases);
}

%end

%hook AFRequestInfo

- (void)setText:(NSString *)text {
    %orig;
    handleQuery(text);
}

%end

%hook SAUIUserUtteranceView

- (NSString *)text {
    NSString *t = %orig;
    if (t.length > 0) handleQuery(t);
    return t;
}

- (void)setText:(NSString *)text {
    %orig;
    handleQuery(text);
}

%end

%hook SiriUIUserUtteranceView

- (void)setText:(NSString *)text {
    %orig;
    handleQuery(text);
}

- (void)didMoveToWindow {
    %orig;
    NSString *t = firstLabelTextInView(self);
    if (t.length > 0) handleQuery(t);
}

- (void)layoutSubviews {
    %orig;
    NSString *t = firstLabelTextInView(self);
    if (t.length > 0) handleQuery(t);
}

%end

%hook SiriSharedUIUserUtteranceView

- (void)setText:(NSString *)text {
    %orig;
    handleQuery(text);
}

- (void)didMoveToWindow {
    %orig;
    NSString *t = firstLabelTextInView(self);
    if (t.length > 0) handleQuery(t);
}

- (void)layoutSubviews {
    %orig;
    NSString *t = firstLabelTextInView(self);
    if (t.length > 0) handleQuery(t);
}

%end

%hook SiriSharedUICompactConversationView

- (void)didMoveToWindow {
    %orig;
    registerAssistantView(self);
    if (gEnabled && gAlwaysUseGemini && gPendingGeminiReply.length > 0) {
        updateSiriBoxText(gPendingGeminiReply);
    }
}

%end

%hook SiriUIAceObjectViewController

- (void)setAceObject:(id)aceObject {
    %orig;
    if (!gEnabled || !gAlwaysUseGemini || !aceObject) return;

    Class userClass = NSClassFromString(@"SAUIUserUtteranceView");
    if (userClass && [aceObject isKindOfClass:userClass] && [aceObject respondsToSelector:@selector(text)]) {
        handleQuery([aceObject text]);
    }
}

%end

%hook SAUIAddViews

- (void)setViews:(NSArray *)views {
    if (gEnabled && gAlwaysUseGemini) {
        NSMutableArray *keptViews = [NSMutableArray array];
        Class userUtteranceClass = NSClassFromString(@"SAUIUserUtteranceView");
        for (id v in views) {
            if (userUtteranceClass && [v isKindOfClass:userUtteranceClass]) {
                if ([v respondsToSelector:@selector(text)]) {
                    handleQuery([v text]);
                }
                [keptViews addObject:v];
            }
        }
        Class utteranceClass = NSClassFromString(@"SAUIAssistantUtteranceView");
        if (utteranceClass) {
            SAUIAssistantUtteranceView *box = [[utteranceClass alloc] init];
            box.text = (gPendingGeminiReply.length > 0) ? gPendingGeminiReply : @"Thinking...";
            box.speakableText = @"";
            [keptViews addObject:box];
            %orig(keptViews);
            return;
        }
    }
    %orig;
}

%end

%hook SiriUIAssistantUtteranceView

- (void)setText:(NSString *)text {
    registerAssistantView(self);
    if (gEnabled && gAlwaysUseGemini) {
        NSString *display = gPendingGeminiReply.length > 0 ? gPendingGeminiReply : @"Thinking...";
        %orig(display);
        return;
    }
    %orig;
}

- (void)didMoveToWindow {
    %orig;
    registerAssistantView(self);
    if (gEnabled && gAlwaysUseGemini && gPendingGeminiReply.length > 0) {
        updateSiriBoxText(gPendingGeminiReply);
    }
}

%end

%hook SiriSharedUIAssistantUtteranceView

- (void)setText:(NSString *)text {
    registerAssistantView(self);
    if (gEnabled && gAlwaysUseGemini) {
        NSString *display = gPendingGeminiReply.length > 0 ? gPendingGeminiReply : @"Thinking...";
        %orig(display);
        return;
    }
    %orig;
}

- (void)didMoveToWindow {
    %orig;
    registerAssistantView(self);
    if (gEnabled && gAlwaysUseGemini && gPendingGeminiReply.length > 0) {
        updateSiriBoxText(gPendingGeminiReply);
    }
}

%end

%hook SAUIAssistantUtteranceView

- (void)setText:(NSString *)text {
    registerAssistantView(self);
    if (gEnabled && gAlwaysUseGemini) {
        NSString *display = gPendingGeminiReply.length > 0 ? gPendingGeminiReply : @"Thinking...";
        %orig(display);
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
