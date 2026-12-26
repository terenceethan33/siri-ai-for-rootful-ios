#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <ifaddrs.h>
#import <arpa/inet.h>
#import <net/if.h>
#import <spawn.h>
#import <signal.h>
#import <sys/utsname.h>

extern char **environ;

static NSString *const kSiriAIPrefsPath = @"/var/mobile/Library/Preferences/com.terenceethan33.siriai.plist";
static NSString *const kSiriAIModelsDir = @"/var/mobile/Library/Application Support/SiriAI/models";
static NSString *const kSiriAILlamaServerPath = @"/usr/bin/siriai-llama-server";
static NSString *const kSiriAIWhisperCLIPath = @"/usr/bin/siriai-whisper-cli";
static NSString *const kSiriAIDefaultLocalURL = @"http://127.0.0.1:8080/v1/chat/completions";
static NSString *const kSiriAIWhisperURL = @"https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.en-q5_1.bin";
static NSString *const kSiriAIWhisperFilename = @"ggml-tiny.en-q5_1.bin";

static pid_t gSiriAILlamaPID = 0;

#pragma mark - Helpers

static NSMutableDictionary *SiriAILoadPrefsDict(void) {
    @try {
        NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:kSiriAIPrefsPath];
        if ([dict isKindOfClass:[NSDictionary class]]) {
            return [dict mutableCopy];
        }
    } @catch (NSException *e) {}
    return [NSMutableDictionary dictionary];
}

static void SiriAISavePrefsDict(NSMutableDictionary *prefs) {
    if (![prefs isKindOfClass:[NSDictionary class]]) return;
    [prefs writeToFile:kSiriAIPrefsPath atomically:YES];
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFSTR("com.terenceethan33.siriai/ReloadPrefs"),
        NULL, NULL, YES
    );
}

static id SiriAIPrefValue(NSString *key, id fallback) {
    NSDictionary *prefs = SiriAILoadPrefsDict();
    id val = prefs[key];
    return val ? val : fallback;
}

static void SiriAISetPrefValue(NSString *key, id value) {
    if (!key) return;
    NSMutableDictionary *prefs = SiriAILoadPrefsDict();
    if (value) {
        prefs[key] = value;
    } else {
        [prefs removeObjectForKey:key];
    }
    SiriAISavePrefsDict(prefs);
}

static NSString *SiriAIDeviceMachine(void) {
    struct utsname sysinfo;
    uname(&sysinfo);
    return [NSString stringWithUTF8String:sysinfo.machine] ?: @"";
}

static BOOL SiriAIIsA10OrOlder(void) {
    NSString *m = SiriAIDeviceMachine();
    return [m hasPrefix:@"iPhone9,"] || [m hasPrefix:@"iPhone8,"] || [m hasPrefix:@"iPad6,"] || [m hasPrefix:@"iPad7,"];
}

static BOOL SiriAIIsOnWiFi(void) {
    struct ifaddrs *interfaces = NULL;
    BOOL wifi = NO;
    if (getifaddrs(&interfaces) == 0) {
        struct ifaddrs *temp = interfaces;
        while (temp != NULL) {
            if (temp->ifa_addr && temp->ifa_addr->sa_family == AF_INET) {
                if ((temp->ifa_flags & IFF_UP) && !(temp->ifa_flags & IFF_LOOPBACK)) {
                    NSString *name = [NSString stringWithUTF8String:temp->ifa_name];
                    if ([name isEqualToString:@"en0"]) { wifi = YES; break; }
                }
            }
            temp = temp->ifa_next;
        }
        freeifaddrs(interfaces);
    }
    return wifi;
}

static BOOL SiriAIIsOnCellular(void) {
    struct ifaddrs *interfaces = NULL;
    BOOL cell = NO;
    if (getifaddrs(&interfaces) == 0) {
        struct ifaddrs *temp = interfaces;
        while (temp != NULL) {
            if (temp->ifa_addr && temp->ifa_addr->sa_family == AF_INET) {
                if ((temp->ifa_flags & IFF_UP) && !(temp->ifa_flags & IFF_LOOPBACK)) {
                    NSString *name = [NSString stringWithUTF8String:temp->ifa_name];
                    if ([name hasPrefix:@"pdp_ip"]) { cell = YES; break; }
                }
            }
            temp = temp->ifa_next;
        }
        freeifaddrs(interfaces);
    }
    return cell;
}

static BOOL SiriAIShouldUseOnlineAI(void) {
    if ([SiriAIPrefValue(@"useLocalAI", @NO) boolValue]) return NO;
    if (SiriAIIsOnWiFi()) return YES;
    if (SiriAIIsOnCellular()) return YES;
    return NO;
}

static void SiriAIEnsureModelsDir(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:kSiriAIModelsDir]) {
        [fm createDirectoryAtPath:kSiriAIModelsDir withIntermediateDirectories:YES attributes:nil error:nil];
    }
}

static void SiriAIStopLlamaServer(void) {
    if (gSiriAILlamaPID > 0) {
        kill(gSiriAILlamaPID, SIGTERM);
        gSiriAILlamaPID = 0;
    }
    pid_t pid;
    char *args[] = { "/usr/bin/killall", "siriai-llama-server", NULL };
    posix_spawn(&pid, "/usr/bin/killall", NULL, NULL, args, environ);
}

static void SiriAIShowAlert(UIViewController *vc, NSString *title, NSString *message) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [vc presentViewController:alert animated:YES completion:nil];
    });
}

static NSArray<NSDictionary *> *SiriAILocalModelsList(void) {
    return @[
        @{@"id": @"smollm2-135m-q4", @"title": @"SmolLM2 135M Q4 (105 MB)", @"file": @"SmolLM2-135M-Instruct-Q4_K_M.gguf", @"url": @"https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF/resolve/main/SmolLM2-135M-Instruct-Q4_K_M.gguf"},
        @{@"id": @"smollm2-135m-q8", @"title": @"SmolLM2 135M Q8 (145 MB)", @"file": @"SmolLM2-135M-Instruct-Q8_0.gguf", @"url": @"https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF/resolve/main/SmolLM2-135M-Instruct-Q8_0.gguf"},
        @{@"id": @"smollm2-360m-q2", @"title": @"SmolLM2 360M Q2 (~220 MB)", @"file": @"SmolLM2-360M-Instruct-Q2_K.gguf", @"url": @"https://huggingface.co/bartowski/SmolLM2-360M-Instruct-GGUF/resolve/main/SmolLM2-360M-Instruct-Q2_K.gguf"},
        @{@"id": @"smollm2-360m-q4", @"title": @"SmolLM2 360M Q4 (271 MB)", @"file": @"SmolLM2-360M-Instruct-Q4_K_M.gguf", @"url": @"https://huggingface.co/bartowski/SmolLM2-360M-Instruct-GGUF/resolve/main/SmolLM2-360M-Instruct-Q4_K_M.gguf"},
        @{@"id": @"gemma-3-270m-q2", @"title": @"Gemma 3 270M Q2 (237 MB)", @"file": @"gemma-3-270m-it-UD-Q2_K_XL.gguf", @"url": @"https://huggingface.co/unsloth/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-UD-Q2_K_XL.gguf"},
        @{@"id": @"gemma-3-270m-iq4xs", @"title": @"Gemma 3 270M IQ4_XS (241 MB)", @"file": @"gemma-3-270m-it-IQ4_XS.gguf", @"url": @"https://huggingface.co/unsloth/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-IQ4_XS.gguf"},
        @{@"id": @"gemma-3-270m-q3", @"title": @"Gemma 3 270M Q3 (242 MB)", @"file": @"gemma-3-270m-it-UD-Q3_K_XL.gguf", @"url": @"https://huggingface.co/unsloth/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-UD-Q3_K_XL.gguf"},
        @{@"id": @"gemma-3-270m-q4", @"title": @"Gemma 3 270M Q4 (253 MB • A10 Best)", @"file": @"gemma-3-270m-it-Q4_K_M.gguf", @"url": @"https://huggingface.co/second-state/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-Q4_K_M.gguf"},
        @{@"id": @"gemma-3-270m-q8", @"title": @"Gemma 3 270M Q8 (292 MB)", @"file": @"gemma-3-270m-it-Q8_0.gguf", @"url": @"https://huggingface.co/second-state/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-Q8_0.gguf"},
        @{@"id": @"qwen2.5-0.5b-q4", @"title": @"Qwen2.5 0.5B Q4 (491 MB)", @"file": @"qwen2.5-0.5b-instruct-q4_k_m.gguf", @"url": @"https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_k_m.gguf"},
        @{@"id": @"gemma-3-1b-q4", @"title": @"Gemma 3 1B Q4 (~800 MB)", @"file": @"gemma-3-1b-it-Q4_K_M.gguf", @"url": @"https://huggingface.co/lmstudio-community/gemma-3-1b-it-GGUF/resolve/main/gemma-3-1b-it-Q4_K_M.gguf"},
        @{@"id": @"gemma-3-1b-q8", @"title": @"Gemma 3 1B Q8 (1.07 GB)", @"file": @"google_gemma-3-1b-it-Q8_0.gguf", @"url": @"https://huggingface.co/bartowski/google_gemma-3-1b-it-GGUF/resolve/main/google_gemma-3-1b-it-Q8_0.gguf"},
        @{@"id": @"gemma-2-2b-iq3", @"title": @"Gemma 2 2B IQ3 (1.39 GB)", @"file": @"gemma-2-2b-it-IQ3_M.gguf", @"url": @"https://huggingface.co/bartowski/gemma-2-2b-it-GGUF/resolve/main/gemma-2-2b-it-IQ3_M.gguf"},
        @{@"id": @"gemma-2-2b-q4", @"title": @"Gemma 2 2B Q4 (1.71 GB)", @"file": @"gemma-2-2b-it-Q4_K_M.gguf", @"url": @"https://huggingface.co/bartowski/gemma-2-2b-it-GGUF/resolve/main/gemma-2-2b-it-Q4_K_M.gguf"},
        @{@"id": @"gemma-2-2b-q5", @"title": @"Gemma 2 2B Q5 (1.92 GB)", @"file": @"gemma-2-2b-it-Q5_K_M.gguf", @"url": @"https://huggingface.co/bartowski/gemma-2-2b-it-GGUF/resolve/main/gemma-2-2b-it-Q5_K_M.gguf"}
    ];
}

static NSDictionary *SiriAIFindLocalModel(NSString *modelId) {
    for (NSDictionary *m in SiriAILocalModelsList()) {
        if ([m[@"id"] isEqualToString:modelId]) return m;
    }
    return SiriAILocalModelsList().firstObject;
}

static NSString *SiriAIFormatBytes(unsigned long long bytes) {
    return [NSByteCountFormatter stringFromByteCount:(long long)bytes countStyle:NSByteCountFormatterCountStyleFile];
}

#pragma mark - Local Model Library Controller

@interface SiriAILocalModelLibraryController : UITableViewController
@property (nonatomic, strong) NSArray<NSDictionary *> *models;
@property (nonatomic, copy) NSString *selectedId;
@end

@implementation SiriAILocalModelLibraryController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Local Model Library";
    self.models = SiriAILocalModelsList();
    self.selectedId = SiriAIPrefValue(@"localModelId", @"smollm2-135m-q4");
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.models.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"LMCell"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"LMCell"];
    NSDictionary *m = self.models[indexPath.row];
    NSString *path = [kSiriAIModelsDir stringByAppendingPathComponent:m[@"file"]];
    BOOL downloaded = [[NSFileManager defaultManager] fileExistsAtPath:path];
    cell.textLabel.text = m[@"title"];
    cell.detailTextLabel.text = downloaded ? @"Downloaded ✓" : @"Tap Download Selected Model on previous screen";
    cell.accessoryType = [m[@"id"] isEqualToString:self.selectedId] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *m = self.models[indexPath.row];
    self.selectedId = m[@"id"];
    SiriAISetPrefValue(@"localModelId", m[@"id"]);
    SiriAISetPrefValue(@"localModelPath", [kSiriAIModelsDir stringByAppendingPathComponent:m[@"file"]]);
    [self.tableView reloadData];
}
@end

#pragma mark - Files Installed Controller

@interface SiriAIFilesInstalledController : UITableViewController
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *systemFiles;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *downloadedFiles;
@end

@implementation SiriAIFilesInstalledController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Files Installed";
    [self reloadFileList];
}

- (void)reloadFileList {
    NSFileManager *fm = [NSFileManager defaultManager];
    self.systemFiles = [NSMutableArray array];
    self.downloadedFiles = [NSMutableArray array];

    NSArray *bins = @[
        @{@"name": @"Local AI Engine (llama.cpp)", @"path": kSiriAILlamaServerPath},
        @{@"name": @"Offline Voice (whisper.cpp)", @"path": kSiriAIWhisperCLIPath}
    ];
    for (NSDictionary *b in bins) {
        NSString *p = b[@"path"];
        BOOL exists = [fm fileExistsAtPath:p];
        unsigned long long size = 0;
        if (exists) {
            NSDictionary *attrs = [fm attributesOfItemAtPath:p error:nil];
            size = [attrs fileSize];
        }
        [self.systemFiles addObject:@{
            @"name": b[@"name"],
            @"path": p,
            @"status": exists ? [NSString stringWithFormat:@"Installed • %@", SiriAIFormatBytes(size)] : @"Not Installed",
            @"deletable": @NO
        }];
    }

    SiriAIEnsureModelsDir();
    NSArray *contents = [fm contentsOfDirectoryAtPath:kSiriAIModelsDir error:nil] ?: @[];
    for (NSString *file in contents) {
        if ([file hasPrefix:@"."]) continue;
        NSString *full = [kSiriAIModelsDir stringByAppendingPathComponent:file];
        NSDictionary *attrs = [fm attributesOfItemAtPath:full error:nil];
        unsigned long long size = [attrs fileSize];
        [self.downloadedFiles addObject:@{
            @"name": file,
            @"path": full,
            @"status": SiriAIFormatBytes(size),
            @"deletable": @YES
        }];
    }
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? @"Bundled Engines" : @"Downloaded Models (Swipe to Delete)";
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return self.systemFiles.count;
    return self.downloadedFiles.count > 0 ? self.downloadedFiles.count : 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"FileCell"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"FileCell"];
    if (indexPath.section == 0) {
        NSDictionary *f = self.systemFiles[indexPath.row];
        cell.textLabel.text = f[@"name"];
        cell.detailTextLabel.text = f[@"status"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if (self.downloadedFiles.count == 0) {
        cell.textLabel.text = @"No downloaded models yet";
        cell.detailTextLabel.text = kSiriAIModelsDir;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else {
        NSDictionary *f = self.downloadedFiles[indexPath.row];
        cell.textLabel.text = f[@"name"];
        cell.detailTextLabel.text = f[@"status"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return indexPath.section == 1 && self.downloadedFiles.count > 0;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle == UITableViewCellEditingStyleDelete && indexPath.section == 1 && indexPath.row < self.downloadedFiles.count) {
        NSDictionary *f = self.downloadedFiles[indexPath.row];
        [[NSFileManager defaultManager] removeItemAtPath:f[@"path"] error:nil];
        [self reloadFileList];
    }
}

@end

#pragma mark - Orb + Chat UI Controller (Liquid Glass Style)

@interface SiriAIOrbChatViewController : UIViewController <UITextFieldDelegate>
@property (nonatomic, strong) UIView *orbView;
@property (nonatomic, strong) UILabel *replyLabel;
@property (nonatomic, strong) UIVisualEffectView *pillView;
@property (nonatomic, strong) UITextField *inputField;
@property (nonatomic, strong) UIButton *sendButton;
@property (nonatomic, strong) AVSpeechSynthesizer *synthesizer;
@end

@implementation SiriAIOrbChatViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"SiriAI";
    self.view.backgroundColor = [UIColor blackColor];
    self.synthesizer = [[AVSpeechSynthesizer alloc] init];

    CGFloat w = self.view.bounds.size.width;
    self.orbView = [[UIView alloc] initWithFrame:CGRectMake((w - 116) / 2.0, 125, 116, 116)];
    self.orbView.layer.cornerRadius = 58;
    self.orbView.backgroundColor = [UIColor systemIndigoColor];
    self.orbView.layer.shadowColor = [UIColor systemCyanColor].CGColor;
    self.orbView.layer.shadowRadius = 28;
    self.orbView.layer.shadowOpacity = 0.9;
    self.orbView.layer.shadowOffset = CGSizeZero;
    self.orbView.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    [self.view addSubview:self.orbView];
    [self startOrbPulse];

    self.replyLabel = [[UILabel alloc] initWithFrame:CGRectMake(22, 268, w - 44, 240)];
    self.replyLabel.numberOfLines = 0;
    self.replyLabel.textAlignment = NSTextAlignmentCenter;
    self.replyLabel.textColor = [UIColor whiteColor];
    self.replyLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
    self.replyLabel.text = SiriAIShouldUseOnlineAI() ? @"Online AI ready. Ask anything!" : @"Offline Local AI ready.";
    self.replyLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [self.view addSubview:self.replyLabel];

    CGFloat bottomY = self.view.bounds.size.height - 134;
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
    self.pillView = [[UIVisualEffectView alloc] initWithEffect:blur];
    self.pillView.frame = CGRectMake(16, bottomY, w - 32, 52);
    self.pillView.layer.cornerRadius = 26;
    self.pillView.clipsToBounds = YES;
    self.pillView.layer.borderWidth = 1.0;
    self.pillView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.28].CGColor;
    self.pillView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleTopMargin;
    [self.view addSubview:self.pillView];

    self.inputField = [[UITextField alloc] initWithFrame:CGRectMake(18, 4, self.pillView.bounds.size.width - 96, 44)];
    self.inputField.textColor = [UIColor whiteColor];
    self.inputField.attributedPlaceholder = [[NSAttributedString alloc] initWithString:@"Ask SiriAI..." attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.55]}];
    self.inputField.delegate = self;
    self.inputField.returnKeyType = UIReturnKeySend;
    self.inputField.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [self.pillView.contentView addSubview:self.inputField];

    self.sendButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.sendButton.frame = CGRectMake(self.pillView.bounds.size.width - 74, 4, 62, 44);
    [self.sendButton setTitle:@"Send" forState:UIControlStateNormal];
    [self.sendButton setTitleColor:[UIColor systemCyanColor] forState:UIControlStateNormal];
    self.sendButton.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    self.sendButton.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    [self.sendButton addTarget:self action:@selector(sendTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.pillView.contentView addSubview:self.sendButton];
}

- (void)startOrbPulse {
    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    pulse.fromValue = @(0.92);
    pulse.toValue = @(1.09);
    pulse.duration = 1.35;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    [self.orbView.layer addAnimation:pulse forKey:@"pulse"];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [self sendTapped];
    return YES;
}

- (void)sendTapped {
    NSString *prompt = [self.inputField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (prompt.length == 0) return;
    [self.inputField resignFirstResponder];
    self.inputField.text = @"";
    self.replyLabel.text = @"Thinking...";

    if (!SiriAIShouldUseOnlineAI()) {
        [self sendOpenAICompatibleRequest:prompt urlStr:SiriAIPrefValue(@"localURL", kSiriAIDefaultLocalURL) apiKey:@"" model:@"local" includeSystem:NO];
        return;
    }

    NSString *provider = SiriAIPrefValue(@"provider", @"gemini");
    if ([provider isEqualToString:@"openai"]) {
        [self sendOpenAICompatibleRequest:prompt urlStr:@"https://api.openai.com/v1/chat/completions" apiKey:SiriAIPrefValue(@"openaiApiKey", @"") model:SiriAIPrefValue(@"openaiModel", @"gpt-4o-mini") includeSystem:YES];
    } else {
        [self sendGeminiRequest:prompt];
    }
}

- (void)sendOpenAICompatibleRequest:(NSString *)prompt urlStr:(NSString *)urlStr apiKey:(NSString *)apiKey model:(NSString *)model includeSystem:(BOOL)includeSystem {
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) { self.replyLabel.text = @"Invalid URL."; return; }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 90;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    if ([apiKey isKindOfClass:[NSString class]] && apiKey.length > 0) {
        [req setValue:[NSString stringWithFormat:@"Bearer %@", apiKey] forHTTPHeaderField:@"Authorization"];
    }
    NSMutableArray *messages = [NSMutableArray array];
    if (includeSystem) {
        [messages addObject:@{@"role": @"system", @"content": @"You are SiriAI, a concise helpful assistant."}];
    }
    [messages addObject:@{@"role": @"user", @"content": prompt}];
    NSMutableDictionary *body = [@{@"model": model ?: @"local", @"messages": messages} mutableCopy];
    if (!includeSystem && SiriAIIsA10OrOlder()) body[@"max_tokens"] = @80;
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    __weak typeof(self) weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger code = [(NSHTTPURLResponse *)response statusCode];
        NSString *text = nil;
        if (error) {
            text = error.localizedDescription;
        } else if (data) {
            NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSArray *choices = [json isKindOfClass:[NSDictionary class]] ? json[@"choices"] : nil;
            if ([choices isKindOfClass:[NSArray class]] && choices.count > 0) {
                text = choices[0][@"message"][@"content"];
            }
            if (!text || text.length == 0) {
                NSDictionary *errObj = [json isKindOfClass:[NSDictionary class]] ? json[@"error"] : nil;
                text = errObj[@"message"]
                    ? [NSString stringWithFormat:@"Server (HTTP %ld): %@", (long)code, errObj[@"message"]]
                    : [NSString stringWithFormat:@"Empty reply (HTTP %ld)", (long)code];
            }
        }
        [weakSelf showAndSpeak:text ?: @"No response."];
    }] resume];
}

- (void)sendGeminiRequest:(NSString *)prompt {
    NSString *key = SiriAIPrefValue(@"geminiApiKey", @"");
    if (![key isKindOfClass:[NSString class]] || key.length == 0) {
        self.replyLabel.text = @"Add your Gemini API Key in SiriAI Settings.";
        return;
    }
    NSString *model = SiriAIPrefValue(@"geminiModel", @"gemini-3.5-flash");
    NSString *urlStr = [NSString stringWithFormat:@"https://generativelanguage.googleapis.com/v1beta/models/%@:generateContent?key=%@", model, key];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) return;

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 90;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];

    NSString *thinking = SiriAIPrefValue(@"geminiThinking", @"LOW");
    if ([model isEqualToString:@"gemini-4-hydrogen"] && [thinking isEqualToString:@"MINIMAL"]) thinking = @"LOW";
    NSDictionary *body = @{
        @"contents": @[@{@"parts": @[@{@"text": prompt}]}],
        @"generationConfig": @{@"thinkingConfig": @{@"thinkingLevel": thinking}}
    };
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    __weak typeof(self) weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger code = [(NSHTTPURLResponse *)response statusCode];
        NSString *text = nil;
        if (error) {
            text = error.localizedDescription;
        } else if (data) {
            NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSArray *cands = [json isKindOfClass:[NSDictionary class]] ? json[@"candidates"] : nil;
            if ([cands isKindOfClass:[NSArray class]] && cands.count > 0) {
                NSArray *parts = cands[0][@"content"][@"parts"];
                if ([parts isKindOfClass:[NSArray class]] && parts.count > 0) text = parts[0][@"text"];
            }
            if (!text || text.length == 0) {
                NSDictionary *errObj = [json isKindOfClass:[NSDictionary class]] ? json[@"error"] : nil;
                text = errObj[@"message"]
                    ? [NSString stringWithFormat:@"Gemini (HTTP %ld): %@", (long)code, errObj[@"message"]]
                    : [NSString stringWithFormat:@"Empty reply (HTTP %ld)", (long)code];
            }
        }
        [weakSelf showAndSpeak:text ?: @"No response."];
    }] resume];
}

- (void)showAndSpeak:(NSString *)text {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.replyLabel.text = text;
        AVSpeechUtterance *u = [AVSpeechUtterance speechUtteranceWithString:text];
        [self.synthesizer speakUtterance:u];
    });
}

@end

#pragma mark - Root List Controller

@interface SiriAIRootListController : PSListController <NSURLSessionDownloadDelegate>
@property (nonatomic, strong) NSDictionary *downloadingModel;
@property (nonatomic, strong) NSURLSessionDownloadTask *downloadTask;
@end

@implementation SiriAIRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [[self loadSpecifiersFromPlistName:@"Root" target:self] mutableCopy];
    }
    return _specifiers;
}

- (void)openLocalModelLibrary {
    [self.navigationController pushViewController:[[SiriAILocalModelLibraryController alloc] initWithStyle:UITableViewStyleInsetGrouped] animated:YES];
}

- (void)downloadSelectedModel {
    if (self.downloadTask) {
        SiriAIShowAlert(self, @"Downloading", @"Wait for the current download to finish.");
        return;
    }
    NSString *modelId = SiriAIPrefValue(@"localModelId", @"smollm2-135m-q4");
    NSDictionary *m = SiriAIFindLocalModel(modelId);
    if (!m) return;
    SiriAIEnsureModelsDir();
    self.downloadingModel = m;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration] delegate:self delegateQueue:[NSOperationQueue mainQueue]];
    self.downloadTask = [session downloadTaskWithURL:[NSURL URLWithString:m[@"url"]]];
    [self.downloadTask resume];
    SiriAIShowAlert(self, @"Downloading", [NSString stringWithFormat:@"Downloading %@...", m[@"title"]]);
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask didFinishDownloadingToURL:(NSURL *)location {
    if (!self.downloadingModel) return;
    NSString *dest = [kSiriAIModelsDir stringByAppendingPathComponent:self.downloadingModel[@"file"]];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:dest error:nil];
    NSError *err = nil;
    [fm moveItemAtURL:location toURL:[NSURL fileURLWithPath:dest] error:&err];
    if (!err) {
        SiriAISetPrefValue(@"localModelPath", dest);
        SiriAIShowAlert(self, @"Saved", self.downloadingModel[@"title"]);
    } else {
        SiriAIShowAlert(self, @"Save Failed", err.localizedDescription);
    }
    self.downloadTask = nil;
    self.downloadingModel = nil;
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (error) SiriAIShowAlert(self, @"Download Error", error.localizedDescription);
    self.downloadTask = nil;
    self.downloadingModel = nil;
}

- (void)startLocalServer {
    NSString *modelId = SiriAIPrefValue(@"localModelId", @"smollm2-135m-q4");
    NSDictionary *m = SiriAIFindLocalModel(modelId);
    NSString *modelPath = SiriAIPrefValue(@"localModelPath", [kSiriAIModelsDir stringByAppendingPathComponent:m[@"file"]]);
    if (![[NSFileManager defaultManager] fileExistsAtPath:modelPath]) {
        SiriAIShowAlert(self, @"No Model Downloaded", @"Tap Download Selected Model first.");
        return;
    }
    if (![[NSFileManager defaultManager] fileExistsAtPath:kSiriAILlamaServerPath]) {
        SiriAIShowAlert(self, @"Server Missing", @"siriai-llama-server not found.");
        return;
    }
    SiriAIStopLlamaServer();
    BOOL lowRAM = SiriAIIsA10OrOlder();
    const char *ctx = lowRAM ? "512" : "1024";
    const char *threads = lowRAM ? "2" : "4";
    char *args[] = {
        (char *)[kSiriAILlamaServerPath UTF8String],
        "-m", (char *)[modelPath UTF8String],
        "-c", (char *)ctx,
        "-t", (char *)threads,
        "--host", "127.0.0.1",
        "--port", "8080",
        NULL
    };
    int status = posix_spawn(&gSiriAILlamaPID, [kSiriAILlamaServerPath UTF8String], NULL, NULL, args, environ);
    SiriAIShowAlert(self, status == 0 ? @"Local Server Started" : @"Start Failed",
                    status == 0 ? [NSString stringWithFormat:@"Running (-c %s -t %s) on 127.0.0.1:8080", ctx, threads]
                                : [NSString stringWithFormat:@"posix_spawn returned %d", status]);
}

- (void)stopLocalServer {
    SiriAIStopLlamaServer();
    SiriAIShowAlert(self, @"Stopped", @"Local server stopped.");
}

- (void)downloadWhisperModel {
    SiriAIEnsureModelsDir();
    SiriAIShowAlert(self, @"Downloading", @"Downloading Whisper offline voice model (32 MB)...");
    [[[NSURLSession sharedSession] downloadTaskWithURL:[NSURL URLWithString:kSiriAIWhisperURL] completionHandler:^(NSURL *location, NSURLResponse *response, NSError *error) {
        if (error || !location) {
            SiriAIShowAlert(self, @"Failed", error.localizedDescription ?: @"Unknown error");
            return;
        }
        NSString *dest = [kSiriAIModelsDir stringByAppendingPathComponent:kSiriAIWhisperFilename];
        [[NSFileManager defaultManager] removeItemAtPath:dest error:nil];
        NSError *mvErr = nil;
        [[NSFileManager defaultManager] moveItemAtURL:location toURL:[NSURL fileURLWithPath:dest] error:&mvErr];
        SiriAIShowAlert(self, mvErr ? @"Error" : @"Saved", mvErr ? mvErr.localizedDescription : @"Offline Voice Model installed.");
    }] resume];
}

- (void)openFilesInstalled {
    [self.navigationController pushViewController:[[SiriAIFilesInstalledController alloc] initWithStyle:UITableViewStyleInsetGrouped] animated:YES];
}

- (void)openOrbChat {
    [self.navigationController pushViewController:[[SiriAIOrbChatViewController alloc] init] animated:YES];
}

- (void)respringDevice {
    SiriAIStopLlamaServer();
    pid_t pid;
    char *args[] = { "/usr/bin/sbreload", NULL };
    posix_spawn(&pid, "/usr/bin/sbreload", NULL, NULL, args, environ);
}

@end
