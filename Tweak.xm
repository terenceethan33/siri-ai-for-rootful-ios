#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <ifaddrs.h>
#import <arpa/inet.h>
#import <net/if.h>
#import <sys/utsname.h>

static NSString *const kSiriAIPrefsPath = @"/var/mobile/Library/Preferences/com.terenceethan33.siriai.plist";
static NSString *const kSiriAIDefaultLocalURL = @"http://127.0.0.1:8080/v1/chat/completions";

static BOOL gEnabled = YES;
static BOOL gUseLocalAI = NO;
static NSString *gProvider = @"gemini";
static NSString *gGeminiKey = @"";
static NSString *gGeminiModel = @"gemini-3.5-flash";
static NSString *gGeminiThinking = @"LOW";
static NSString *gOpenAIKey = @"";
static NSString *gOpenAIModel = @"gpt-4o-mini";
static NSString *gLocalURL = @"http://127.0.0.1:8080/v1/chat/completions";

static void SiriAILoadPrefs(void) {
    @try {
        NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:kSiriAIPrefsPath];
        if (![prefs isKindOfClass:[NSDictionary class]]) return;
        if ([prefs[@"enabled"] respondsToSelector:@selector(boolValue)]) gEnabled = [prefs[@"enabled"] boolValue];
        if ([prefs[@"useLocalAI"] respondsToSelector:@selector(boolValue)]) gUseLocalAI = [prefs[@"useLocalAI"] boolValue];
        if ([prefs[@"provider"] isKindOfClass:[NSString class]]) gProvider = prefs[@"provider"];
        if ([prefs[@"geminiApiKey"] isKindOfClass:[NSString class]]) gGeminiKey = prefs[@"geminiApiKey"];
        if ([prefs[@"geminiModel"] isKindOfClass:[NSString class]]) gGeminiModel = prefs[@"geminiModel"];
        if ([prefs[@"geminiThinking"] isKindOfClass:[NSString class]]) gGeminiThinking = prefs[@"geminiThinking"];
        if ([prefs[@"openaiApiKey"] isKindOfClass:[NSString class]]) gOpenAIKey = prefs[@"openaiApiKey"];
        if ([prefs[@"openaiModel"] isKindOfClass:[NSString class]]) gOpenAIModel = prefs[@"openaiModel"];
        if ([prefs[@"localURL"] isKindOfClass:[NSString class]] && [prefs[@"localURL"] length] > 0) gLocalURL = prefs[@"localURL"];
    } @catch (NSException *e) {}
}

static BOOL SiriAIIsA10OrOlder(void) {
    struct utsname sysinfo;
    uname(&sysinfo);
    NSString *m = [NSString stringWithUTF8String:sysinfo.machine] ?: @"";
    return [m hasPrefix:@"iPhone9,"] || [m hasPrefix:@"iPhone8,"] || [m hasPrefix:@"iPad6,"] || [m hasPrefix:@"iPad7,"];
}

static BOOL SiriAIHasInternet(void) {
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

@interface SiriAIOverlayController : UIViewController <UITextFieldDelegate>
@property (nonatomic, strong) UILabel *replyLabel;
@property (nonatomic, strong) UITextField *inputField;
@property (nonatomic, strong) AVSpeechSynthesizer *synthesizer;
@end

@implementation SiriAIOverlayController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.65];
    self.synthesizer = [[AVSpeechSynthesizer alloc] init];

    CGFloat w = self.view.bounds.size.width;
    UIView *orb = [[UIView alloc] initWithFrame:CGRectMake((w - 86) / 2.0, 110, 86, 86)];
    orb.layer.cornerRadius = 43;
    orb.backgroundColor = [UIColor systemIndigoColor];
    orb.layer.shadowColor = [UIColor systemCyanColor].CGColor;
    orb.layer.shadowRadius = 22;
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
    BOOL online = !gUseLocalAI && SiriAIHasInternet();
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

    BOOL online = !gUseLocalAI && SiriAIHasInternet();
    if (!online) {
        [self callOpenAIStyle:prompt urlStr:gLocalURL apiKey:@"" model:@"local" includeSystem:NO];
    } else if ([gProvider isEqualToString:@"openai"]) {
        [self callOpenAIStyle:prompt urlStr:@"https://api.openai.com/v1/chat/completions" apiKey:gOpenAIKey model:gOpenAIModel includeSystem:YES];
    } else {
        [self callGemini:prompt];
    }
}

- (void)callOpenAIStyle:(NSString *)prompt urlStr:(NSString *)urlStr apiKey:(NSString *)key model:(NSString *)model includeSystem:(BOOL)includeSystem {
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) return;
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 90;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    if (key.length > 0) [req setValue:[NSString stringWithFormat:@"Bearer %@", key] forHTTPHeaderField:@"Authorization"];
    NSMutableArray *msgs = [NSMutableArray array];
    if (includeSystem) [msgs addObject:@{@"role": @"system", @"content": @"You are SiriAI, a concise helpful assistant."}];
    [msgs addObject:@{@"role": @"user", @"content": prompt}];
    NSMutableDictionary *body = [@{@"model": model ?: @"local", @"messages": msgs} mutableCopy];
    if (!includeSystem && SiriAIIsA10OrOlder()) body[@"max_tokens"] = @80;
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    __weak typeof(self) weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger code = [(NSHTTPURLResponse *)response statusCode];
        NSString *text = error ? error.localizedDescription : nil;
        if (!text && data) {
            NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSArray *choices = [json isKindOfClass:[NSDictionary class]] ? json[@"choices"] : nil;
            if ([choices isKindOfClass:[NSArray class]] && choices.count > 0) text = choices[0][@"message"][@"content"];
            if (!text.length) text = json[@"error"][@"message"] ?: [NSString stringWithFormat:@"Empty reply (HTTP %ld)", (long)code];
        }
        [weakSelf speakReply:text ?: @"No response."];
    }] resume];
}

- (void)callGemini:(NSString *)prompt {
    if (gGeminiKey.length == 0) { [self speakReply:@"Add your Gemini API Key in Settings."]; return; }
    NSString *urlStr = [NSString stringWithFormat:@"https://generativelanguage.googleapis.com/v1beta/models/%@:generateContent?key=%@", gGeminiModel, gGeminiKey];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 90;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    NSString *thinking = ([gGeminiModel isEqualToString:@"gemini-4-hydrogen"] && [gGeminiThinking isEqualToString:@"MINIMAL"]) ? @"LOW" : gGeminiThinking;
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{
        @"contents": @[@{@"parts": @[@{@"text": prompt}]}],
        @"generationConfig": @{@"thinkingConfig": @{@"thinkingLevel": thinking}}
    } options:0 error:nil];

    __weak typeof(self) weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger code = [(NSHTTPURLResponse *)response statusCode];
        NSString *text = error ? error.localizedDescription : nil;
        if (!text && data) {
            NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSArray *cands = [json isKindOfClass:[NSDictionary class]] ? json[@"candidates"] : nil;
            if ([cands isKindOfClass:[NSArray class]] && cands.count > 0) {
                NSArray *parts = cands[0][@"content"][@"parts"];
                if ([parts isKindOfClass:[NSArray class]] && parts.count > 0) text = parts[0][@"text"];
            }
            if (!text.length) text = json[@"error"][@"message"] ?: [NSString stringWithFormat:@"Empty reply (HTTP %ld)", (long)code];
        }
        [weakSelf speakReply:text ?: @"No response."];
    }] resume];
}

- (void)speakReply:(NSString *)text {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.replyLabel.text = text;
        [self.synthesizer speakUtterance:[AVSpeechUtterance speechUtteranceWithString:text]];
    });
}

@end

static void SiriAIPresentOverlay(void) {
    SiriAILoadPrefs();
    if (!gEnabled) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *win = nil;
        for (UIWindow *w in [UIApplication sharedApplication].windows) {
            if (w.isKeyWindow) { win = w; break; }
        }
        UIViewController *top = win.rootViewController;
        while (top.presentedViewController) top = top.presentedViewController;
        if ([top isKindOfClass:[SiriAIOverlayController class]] || !top) return;
        SiriAIOverlayController *vc = [[SiriAIOverlayController alloc] init];
        vc.modalPresentationStyle = UIModalPresentationOverFullScreen;
        [top presentViewController:vc animated:YES completion:nil];
    });
}

%hook UIStatusBarWindow
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    %orig;
    UITouch *t = [touches anyObject];
    if (t.tapCount == 2) {
        SiriAIPresentOverlay();
    }
}
%end

static void SiriAIReloadPrefsCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    SiriAILoadPrefs();
}

%ctor {
    SiriAILoadPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        SiriAIReloadPrefsCallback,
        CFSTR("com.terenceethan33.siriai/ReloadPrefs"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately
    );
}
