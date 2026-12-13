#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <notify.h>

#define kPrefsSuite @"com.terenceethan33.siriai"
#define kPrefsPath @"/var/mobile/Library/Preferences/com.terenceethan33.siriai.plist"
#define kPrefsChangedNotification "com.terenceethan33.siriai/prefsChanged"

// -----------------------------------------------------------------------------
// Private Siri / AssistantServices / SiriUI Interfaces (iOS 15.0.0 - 16.0.0)
// -----------------------------------------------------------------------------

@interface AFRequestInfo : NSObject
@property (nonatomic, copy) NSString *text;
@end

@interface AFUserUtterance : NSObject
- (NSString *)bestTextInterpretation;
@end

@interface SAUIUserUtteranceView : NSObject
@property (nonatomic, copy) NSString *text;
@end

@interface SAUIAssistantUtteranceView : NSObject
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSString *speakableText;
@end

@interface SiriUIAssistantUtteranceView : UIView
@end

@interface AFUISiriSession : NSObject
- (void)assistantConnection:(id)connection receivedCommand:(id)command;
@end

@interface VSSpeechSynthesizer : NSObject
- (id)startSpeakingRequest:(id)request;
- (id)startSpeakingString:(id)string;
@end

@interface VSSpeechRequest : NSObject
@property (nonatomic, copy) NSString *text;
@end

@interface SiriTTSSpeechRequest : NSObject
@property (nonatomic, copy) NSString *text;
@end

// -----------------------------------------------------------------------------
// Preferences & State
// -----------------------------------------------------------------------------

static BOOL gEnabled = YES;
static BOOL gAlwaysUseGemini = YES;
static BOOL gSpeakResponse = YES;
static NSString *gAPIKey = @"";
static NSString *gModel = @"gemini-4-hydrogen";
static NSString *gSystemPrompt = @"You are SiriAI powered by Gemini. Answer concisely in 1 to 3 clear sentences suitable for voice playback.";

static AVSpeechSynthesizer *gSynthesizer = nil;
static NSString *gLastHandledQuery = nil;
static NSDate *gLastHandledDate = nil;
static NSDate *gSuppressAppleSiriUntil = nil;
static UIWindow *gAlertWindow = nil;
__weak static UIView *gLastSiriBubbleView = nil;
static NSString *gLatestGeminiReply = nil;
static NSTimer *gDebounceTimer = nil;
static NSString *gPendingQuery = nil;

static BOOL isAssistantDaemonProcess(void) {
    NSString *procName = [NSProcessInfo processInfo].processName;
    return [procName isEqualToString:@"assistantd"];
}

static BOOL isModelBlocked(NSString *modelId) {
    if (!modelId || modelId.length == 0) return YES;

    NSString *lower = [modelId lowercaseString];
    if ([lower isEqualToString:@"gemini-3.5-flash-lite"]) return NO;

    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:@"^gemini-([0-9]+)(?:\\.([0-9]+))?" options:0 error:nil];
    NSTextCheckingResult *match = [regex firstMatchInString:lower options:0 range:NSMakeRange(0, lower.length)];
    if (!match) return YES;

    NSInteger major = [[lower substringWithRange:[match rangeAtIndex:1]] integerValue];
    NSInteger minor = ([match rangeAtIndex:2].location != NSNotFound)
        ? [[lower substringWithRange:[match rangeAtIndex:2]] integerValue]
        : 0;

    if (major > 3) return NO;
    if (major < 3) return YES;
    if (minor < 5) return YES;

    return NO;
}

static void loadPreferences(void) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsSuite);
    NSDictionary *filePrefs = [NSDictionary dictionaryWithContentsOfFile:kPrefsPath];
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kPrefsSuite];

    id enabledVal = filePrefs[@"enabled"] ?: [defaults objectForKey:@"enabled"];
    gEnabled = enabledVal ? [enabledVal boolValue] : YES;

    id alwaysVal = filePrefs[@"alwaysUseGemini"] ?: [defaults objectForKey:@"alwaysUseGemini"];
    gAlwaysUseGemini = alwaysVal ? [alwaysVal boolValue] : YES;

    id speakVal = filePrefs[@"speakResponse"] ?: [defaults objectForKey:@"speakResponse"];
    gSpeakResponse = speakVal ? [speakVal boolValue] : YES;

    NSString *key = filePrefs[@"apiKey"] ?: [defaults stringForKey:@"apiKey"];
    gAPIKey = key ? [key stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";

    NSString *model = filePrefs[@"model"] ?: [defaults stringForKey:@"model"];
    gModel = (model && model.length > 0) ? model : @"gemini-4-hydrogen";

    NSString *sysPrompt = filePrefs[@"systemPrompt"] ?: [defaults stringForKey:@"systemPrompt"];
    if (sysPrompt && sysPrompt.length > 0) {
        gSystemPrompt = sysPrompt;
    }
}

static void prefsChangedCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    loadPreferences();
}

// -----------------------------------------------------------------------------
// Siri Voice Selection & Audio Output
// -----------------------------------------------------------------------------

static AVSpeechSynthesisVoice *preferredSiriVoice(void) {
    @try {
        Class afPrefsClass = NSClassFromString(@"AFPreferences");
        if (afPrefsClass && [afPrefsClass respondsToSelector:@selector(sharedPreferences)]) {
            id afPrefs = [afPrefsClass performSelector:@selector(sharedPreferences)];
            if (afPrefs && [afPrefs respondsToSelector:@selector(outputVoice)]) {
                id voiceInfo = [afPrefs performSelector:@selector(outputVoice)];
                NSString *lang = [voiceInfo valueForKey:@"languageCode"];
                NSString *name = [voiceInfo valueForKey:@"name"];

                if (name.length > 0) {
                    for (AVSpeechSynthesisVoice *v in [AVSpeechSynthesisVoice speechVoices]) {
                        if ([v.name localizedCaseInsensitiveContainsString:name] && (!lang.length || [v.language isEqualToString:lang])) {
                            return v;
                        }
                    }
                }
                if (lang.length > 0) {
                    AVSpeechSynthesisVoice *langVoice = [AVSpeechSynthesisVoice voiceWithLanguage:lang];
                    if (langVoice) return langVoice;
                }
            }
        }
    } @catch (NSException *e) {
    }
    return [AVSpeechSynthesisVoice voiceWithLanguage:[AVSpeechSynthesisVoice currentLanguageCode]];
}

static void speakTextIfEnabled(NSString *text) {
    if (!gSpeakResponse || text.length == 0 || isAssistantDaemonProcess()) return;

    dispatch_async(dispatch_get_main_queue(), ^{
        AVAudioSession *session = [AVAudioSession sharedInstance];
        [session setCategory:AVAudioSessionCategoryPlayback
                 withOptions:AVAudioSessionCategoryOptionDuckOthers
                       error:nil];
        [session setActive:YES error:nil];

        if (!gSynthesizer) {
            gSynthesizer = [[AVSpeechSynthesizer alloc] init];
        }
        if (gSynthesizer.isSpeaking) {
            [gSynthesizer stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
        }

        AVSpeechUtterance *utterance = [AVSpeechUtterance speechUtteranceWithString:text];
        utterance.voice = preferredSiriVoice();
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate;
        [gSynthesizer speakUtterance:utterance];
    });
}

// -----------------------------------------------------------------------------
// Siri Text Box Update (with Alert Fallback)
// -----------------------------------------------------------------------------

static BOOL updateLabelsInView(UIView *view, NSString *text) {
    BOOL updated = NO;
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *label = (UILabel *)sub;
            label.numberOfLines = 0;
            label.text = text;
            [label sizeToFit];
            updated = YES;
        }
        if (updateLabelsInView(sub, text)) {
            updated = YES;
        }
    }
    return updated;
}

static void displayGeminiResponse(NSString *responseText) {
    if (isAssistantDaemonProcess()) return;

    dispatch_async(dispatch_get_main_queue(), ^{
        gLatestGeminiReply = [responseText copy];
        UIView *siriBubble = gLastSiriBubbleView;
        if (siriBubble && siriBubble.window) {
            if ([siriBubble respondsToSelector:@selector(setText:)]) {
                [(id)siriBubble setText:responseText];
            }
            BOOL updated = updateLabelsInView(siriBubble, responseText);
            [siriBubble setNeedsLayout];
            [siriBubble layoutIfNeeded];
            if (updated) {
                return;
            }
        }

        UIViewController *rootVC = nil;
        UIWindowScene *activeScene = nil;

        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                if (ws.activationState == UISceneActivationStateForegroundActive || !activeScene) {
                    activeScene = ws;
                }
                for (UIWindow *window in ws.windows) {
                    if (window.isKeyWindow && window.rootViewController) {
                        rootVC = window.rootViewController;
                        break;
                    }
                }
            }
            if (rootVC) break;
        }

        if (!rootVC) {
            if (activeScene) {
                gAlertWindow = [[UIWindow alloc] initWithWindowScene:activeScene];
            } else {
                gAlertWindow = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
            }
            gAlertWindow.windowLevel = UIWindowLevelAlert + 1;
            gAlertWindow.rootViewController = [[UIViewController alloc] init];
            [gAlertWindow makeKeyAndVisible];
            rootVC = gAlertWindow.rootViewController;
        }

        while (rootVC.presentedViewController) {
            rootVC = rootVC.presentedViewController;
        }

        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"SiriAI (Gemini)"
                                                                       message:responseText
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"Copy" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [UIPasteboard generalPasteboard].string = responseText;
            gAlertWindow.hidden = YES;
            gAlertWindow = nil;
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
            gAlertWindow.hidden = YES;
            gAlertWindow = nil;
        }]];

        [rootVC presentViewController:alert animated:YES completion:nil];
    });
}

// -----------------------------------------------------------------------------
// Gemini API Client
// -----------------------------------------------------------------------------

static void queryGeminiWithPrompt(NSString *prompt, void (^completion)(NSString * _Nullable reply, NSError * _Nullable error)) {
    loadPreferences();

    if (isModelBlocked(gModel)) {
        if (completion) {
            completion([NSString stringWithFormat:@"Blocked model: %@. Please select gemini-3.5-flash-lite or newer in Settings > SiriAI.", gModel], nil);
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
    request.timeoutInterval = 20.0;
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

static void dispatchDebouncedQuery(NSString *query) {
    if (isAssistantDaemonProcess()) return;
    loadPreferences();
    if (!gEnabled || !gAlwaysUseGemini) return;

    NSString *trimmed = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return;

    gLatestGeminiReply = nil;
    gSuppressAppleSiriUntil = [NSDate dateWithTimeIntervalSinceNow:12.0];

    dispatch_async(dispatch_get_main_queue(), ^{
        gPendingQuery = [trimmed copy];
        [gDebounceTimer invalidate];
        gDebounceTimer = [NSTimer scheduledTimerWithTimeInterval:0.8 repeats:NO block:^(NSTimer *timer) {
            NSString *finalQuery = gPendingQuery;
            if (!finalQuery.length) return;

            if (gLastHandledQuery && [gLastHandledQuery isEqualToString:finalQuery] && gLastHandledDate) {
                if ([[NSDate date] timeIntervalSinceDate:gLastHandledDate] < 4.0) {
                    return;
                }
            }
            gLastHandledQuery = [finalQuery copy];
            gLastHandledDate = [NSDate date];

            queryGeminiWithPrompt(finalQuery, ^(NSString *reply, NSError *error) {
                if (reply) {
                    speakTextIfEnabled(reply);
                    displayGeminiResponse(reply);
                }
            });
        }];
    });
}

static BOOL shouldSuppressAppleSiri(void) {
    return gEnabled && gAlwaysUseGemini && gSuppressAppleSiriUntil && [[NSDate date] compare:gSuppressAppleSiriUntil] == NSOrderedAscending;
}

static NSString *extractTextFromSpeechRecognized(id command) {
    if (!command) return nil;
    @try {
        id recognition = [command valueForKey:@"recognition"];
        NSArray *phrases = [recognition valueForKey:@"phrases"];
        NSMutableString *sentence = [NSMutableString string];
        for (id phrase in phrases) {
            NSArray *interpretations = [phrase valueForKey:@"interpretations"];
            id firstInterp = [interpretations firstObject];
            NSArray *tokens = [firstInterp valueForKey:@"tokens"];
            for (id token in tokens) {
                NSString *t = [token valueForKey:@"text"];
                if ([t isKindOfClass:[NSString class]] && t.length > 0) {
                    if (sentence.length > 0 && ![[token valueForKey:@"removeSpaceBefore"] boolValue]) {
                        [sentence appendString:@" "];
                    }
                    [sentence appendString:t];
                }
            }
        }
        return [sentence stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    } @catch (NSException *e) {
        return nil;
    }
}

// -----------------------------------------------------------------------------
// Siri Hooks (iOS 15.0.0 - 16.0.0, including 15.8.5 - 15.8.8)
// -----------------------------------------------------------------------------

%group SiriAIHooks

%hook AFUserUtterance

- (NSString *)bestTextInterpretation {
    NSString *text = %orig;
    if (text.length > 0) {
        dispatchDebouncedQuery(text);
    }
    return text;
}

%end

%hook AFUISiriSession

- (void)assistantConnection:(id)connection receivedCommand:(id)command {
    NSString *className = NSStringFromClass([command class]);
    if ([className isEqualToString:@"SASSpeechRecognized"]) {
        NSString *recognized = extractTextFromSpeechRecognized(command);
        if (recognized.length > 0) {
            dispatchDebouncedQuery(recognized);
        }
    }
    %orig;
}

%end

%hook VSSpeechSynthesizer

- (id)startSpeakingRequest:(id)request {
    if (shouldSuppressAppleSiri()) return nil;
    return %orig;
}

- (id)startSpeakingString:(id)string {
    if (shouldSuppressAppleSiri()) return nil;
    return %orig;
}

%end

%hook VSSpeechRequest

- (void)setText:(NSString *)text {
    if (shouldSuppressAppleSiri()) {
        %orig(@"");
        return;
    }
    %orig;
}

%end

%hook SiriTTSSpeechRequest

- (void)setText:(NSString *)text {
    if (shouldSuppressAppleSiri()) {
        %orig(@"");
        return;
    }
    %orig;
}

%end

%hook AFRequestInfo

- (void)setText:(NSString *)text {
    %orig;
    if (text.length > 0) {
        dispatchDebouncedQuery(text);
    }
}

%end

%hook SAUIUserUtteranceView

- (void)setText:(NSString *)text {
    %orig;
    if (text.length > 0) {
        dispatchDebouncedQuery(text);
    }
}

%end

%hook SAUIAssistantUtteranceView

- (void)setText:(NSString *)text {
    if (gEnabled && gAlwaysUseGemini) {
        %orig(gLatestGeminiReply ?: @"Asking Gemini...");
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

%hook SiriUIAssistantUtteranceView

- (void)didMoveToWindow {
    %orig;
    gLastSiriBubbleView = self;
    if (gEnabled && gAlwaysUseGemini && gLatestGeminiReply.length > 0) {
        updateLabelsInView(self, gLatestGeminiReply);
    }
}

- (void)layoutSubviews {
    %orig;
    gLastSiriBubbleView = self;
    if (gEnabled && gAlwaysUseGemini && gLatestGeminiReply.length > 0) {
        updateLabelsInView(self, gLatestGeminiReply);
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
