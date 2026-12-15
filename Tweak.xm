#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <notify.h>

#define kPrefsSuite @"com.terenceethan33.siriai"
#define kPrefsChangedNotification "com.terenceethan33.siriai/prefsChanged"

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

@interface SiriUIAssistantUtteranceView : UIView
- (void)setText:(NSString *)text;
- (NSString *)text;
@end

@interface SiriSharedUIAssistantUtteranceView : UIView
- (void)setText:(NSString *)text;
- (NSString *)text;
@end

@interface SiriUIAceObjectViewController : UIViewController
@property (nonatomic, strong) id aceObject;
@end

@interface AFUISiriViewController : UIViewController
@end

// -----------------------------------------------------------------------------
// Preferences & State
// -----------------------------------------------------------------------------

static BOOL gEnabled = YES;
static BOOL gAlwaysUseGemini = YES;
static BOOL gSpeakResponse = YES;
static NSString *gAPIKey = @"";
static NSString *gModel = @"gemini-3.5-flash-lite";
static NSString *gSystemPrompt = @"You are SiriAI powered by Gemini. Answer concisely in 1 to 3 clear sentences suitable for voice playback.";

static AVSpeechSynthesizer *gSynthesizer = nil;
static NSString *gLastHandledQuery = nil;
static NSDate *gLastHandledDate = nil;
static NSString *gPendingGeminiReply = nil;
static NSHashTable *gAssistantViews = nil;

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
    gModel = (model && model.length > 0) ? model : @"gemini-3.5-flash-lite";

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

static void applyTextToSubviews(UIView *view, NSString *text) {
    if (!view || text.length == 0) return;

    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)view;
        if (label.text.length > 0) {
            label.text = text;
        }
    } else if ([view isKindOfClass:[UITextView class]]) {
        UITextView *textView = (UITextView *)view;
        if (!textView.editable || textView.text.length > 0) {
            textView.text = text;
        }
    }

    for (UIView *sub in view.subviews) {
        applyTextToSubviews(sub, text);
    }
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

static void relayoutParentCollectionView(UIView *view) {
    UIView *sv = view.superview;
    while (sv) {
        if ([sv isKindOfClass:[UICollectionView class]]) {
            [((UICollectionView *)sv).collectionViewLayout invalidateLayout];
            [sv setNeedsLayout];
            [sv layoutIfNeeded];
            break;
        }
        sv = sv.superview;
    }
}

static void updateSiriBoxText(NSString *text) {
    if (!text) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gAssistantViews) return;
        for (id view in [gAssistantViews allObjects]) {
            if (!view) continue;
            if ([view respondsToSelector:@selector(setText:)]) {
                [view setText:text];
            }
            if ([view isKindOfClass:[UIView class]]) {
                UIView *uiView = (UIView *)view;
                applyTextToSubviews(uiView, text);
                [uiView setNeedsLayout];
                [uiView layoutIfNeeded];
                relayoutParentCollectionView(uiView);
            }
        }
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

        NSE
