#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <spawn.h>
#import <sys/sysctl.h>
#import <sys/wait.h>
#import <signal.h>
#import <unistd.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <arpa/inet.h>

extern char **environ;

@interface PSSpecifier (SiriAIPrivate)
- (void)setValues:(NSArray *)values titles:(NSArray *)titles;
@end

@class SiriAILocalAIController;
@class SiriAIOnlineAISettingsController;
@class SiriAIModelSelectionController;

static NSString *const kPrefsDomain = @"com.terenceethan33.siriai";
static NSString *const kModelsDir = @"/var/mobile/Library/Application Support/SiriAI/models";
static NSString *const kLlamaServerBin = @"/usr/bin/siriai-llama-server";
static NSString *const kWhisperBin = @"/usr/bin/siriai-whisper-cli";
static NSString *const kWhisperModelFile = @"ggml-tiny.en-q5_1.bin";
static NSString *const kWhisperModelURL = @"https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.en-q5_1.bin";
static NSString *const kServerPIDFile = @"/tmp/siriai-llama-server.pid";
static NSString *const kVoiceWAVPath = @"/tmp/siriai-voice.wav";

static BOOL SiriAIPrefBool(NSString *key, BOOL fallback) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsDomain);
    id val = (__bridge_transfer id)CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)kPrefsDomain);
    return [val isKindOfClass:[NSNumber class]] ? [(NSNumber *)val boolValue] : fallback;
}

static NSInteger SiriAIPrefInt(NSString *key, NSInteger fallback) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsDomain);
    id val = (__bridge_transfer id)CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)kPrefsDomain);
    return [val isKindOfClass:[NSNumber class]] ? [(NSNumber *)val integerValue] : fallback;
}

static NSString *SiriAIPrefString(NSString *key, NSString *fallback) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsDomain);
    id val = (__bridge_transfer id)CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)kPrefsDomain);
    return ([val isKindOfClass:[NSString class]] && ((NSString *)val).length > 0) ? (NSString *)val : fallback;
}

static void SiriAISetPref(NSString *key, id value) {
    if (key.length == 0) return;
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)value, (__bridge CFStringRef)kPrefsDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsDomain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         CFSTR("com.terenceethan33.siriai/prefsChanged"),
                                         NULL, NULL, true);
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

static BOOL SiriAIIsA10OrNewer(void) {
    NSString *machine = SiriAIDeviceMachine();
    if ([machine hasPrefix:@"iPhone"]) {
        NSArray *parts = [[machine substringFromIndex:6] componentsSeparatedByString:@","];
        return parts.count > 0 && [parts[0] intValue] >= 9;
    }
    return YES;
}

static BOOL SiriAIIsA10(void) {
    return [SiriAIDeviceMachine() hasPrefix:@"iPhone9,"];
}

// 0 = Offline, 1 = Wi-Fi, 2 = Cellular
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

static BOOL SiriAIShouldUseLocalNow(void) {
    if (SiriAIPrefBool(@"useLocalAI", NO)) return YES;
    NSInteger net = SiriAINetworkState();
    BOOL allowCell = SiriAIPrefBool(@"allowCellular", YES);
    if (net == 0) return YES;
    if (net == 2 && !allowCell) return YES;
    return NO;
}

static NSDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *SiriAILocalModelMap(void) {
    return @{
        @"smollm2-135m-q4": @{@"filename": @"SmolLM2-135M-Instruct-Q4_K_M.gguf", @"url": @"https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF/resolve/main/SmolLM2-135M-Instruct-Q4_K_M.gguf"},
        @"smollm2-135m-q8": @{@"filename": @"SmolLM2-135M-Instruct-Q8_0.gguf", @"url": @"https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF/resolve/main/SmolLM2-135M-Instruct-Q8_0.gguf"},
        @"smollm2-360m-q2": @{@"filename": @"SmolLM2-360M-Instruct-Q2_K.gguf", @"url": @"https://huggingface.co/bartowski/SmolLM2-360M-Instruct-GGUF/resolve/main/SmolLM2-360M-Instruct-Q2_K.gguf"},
        @"gemma-3-270m-q2": @{@"filename": @"gemma-3-270m-it-Q2_K.gguf", @"url": @"https://huggingface.co/unsloth/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-Q2_K.gguf"},
        @"gemma-3-270m-iq4xs": @{@"filename": @"gemma-3-270m-it-IQ4_XS.gguf", @"url": @"https://huggingface.co/unsloth/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-IQ4_XS.gguf"},
        @"gemma-3-270m-q3": @{@"filename": @"gemma-3-270m-it-Q3_K_M.gguf", @"url": @"https://huggingface.co/unsloth/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-Q3_K_M.gguf"},
        @"gemma-3-270m-q4": @{@"filename": @"gemma-3-270m-it-Q4_K_M.gguf", @"url": @"https://huggingface.co/second-state/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-Q4_K_M.gguf"},
        @"smollm2-360m-q4": @{@"filename": @"SmolLM2-360M-Instruct-Q4_K_M.gguf", @"url": @"https://huggingface.co/bartowski/SmolLM2-360M-Instruct-GGUF/resolve/main/SmolLM2-360M-Instruct-Q4_K_M.gguf"},
        @"gemma-3-270m-q8": @{@"filename": @"gemma-3-270m-it-Q8_0.gguf", @"url": @"https://huggingface.co/second-state/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-Q8_0.gguf"},
        @"qwen2.5-0.5b-q4": @{@"filename": @"qwen2.5-0.5b-instruct-q4_k_m.gguf", @"url": @"https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_k_m.gguf"},
        @"gemma-3-1b-q4": @{@"filename": @"gemma-3-1b-it-Q4_K_M.gguf", @"url": @"https://huggingface.co/lmstudio-community/gemma-3-1b-it-GGUF/resolve/main/gemma-3-1b-it-Q4_K_M.gguf"},
        @"gemma-3-1b-q8": @{@"filename": @"google_gemma-3-1b-it-Q8_0.gguf", @"url": @"https://huggingface.co/bartowski/google_gemma-3-1b-it-GGUF/resolve/main/google_gemma-3-1b-it-Q8_0.gguf"},
        @"gemma-2-2b-iq3": @{@"filename": @"gemma-2-2b-it-IQ3_M.gguf", @"url": @"https://huggingface.co/bartowski/gemma-2-2b-it-GGUF/resolve/main/gemma-2-2b-it-IQ3_M.gguf"},
        @"gemma-2-2b-q4": @{@"filename": @"gemma-2-2b-it-Q4_K_M.gguf", @"url": @"https://huggingface.co/bartowski/gemma-2-2b-it-GGUF/resolve/main/gemma-2-2b-it-Q4_K_M.gguf"},
        @"gemma-2-2b-q5": @{@"filename": @"gemma-2-2b-it-Q5_K_M.gguf", @"url": @"https://huggingface.co/bartowski/gemma-2-2b-it-GGUF/resolve/main/gemma-2-2b-it-Q5_K_M.gguf"}
    };
}

static void SiriAIStopServerSilently(void) {
    NSString *pidStr = [NSString stringWithContentsOfFile:kServerPIDFile encoding:NSUTF8StringEncoding error:nil];
    pid_t pid = (pid_t)pidStr.intValue;
    if (pid > 0) kill(pid, SIGTERM);
    [[NSFileManager defaultManager] removeItemAtPath:kServerPIDFile error:nil];
}

// MARK: - Subpage: Model Version Picker (Static)
@interface SiriAIVersionPickerController : PSListController
@property (nonatomic, copy) NSString *pageTitle;
@property (nonatomic, copy) NSString *prefKey;
@property (nonatomic, copy) NSString *defaultVal;
@property (nonatomic, strong) NSArray<NSString *> *modelValues;
@property (nonatomic, strong) NSArray<NSString *> *modelTitles;
@end

@implementation SiriAIVersionPickerController

- (NSArray *)specifiers {
    if (!_specifiers) {
        self.title = self.pageTitle;
        NSMutableArray *list = [NSMutableArray array];
        [list addObject:[PSSpecifier groupSpecifierWithName:self.pageTitle]];

        NSString *current = SiriAIPrefString(self.prefKey, self.defaultVal);
        for (NSUInteger i = 0; i < self.modelValues.count; i++) {
            PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:self.modelTitles[i]
                                                               target:self
                                                                  set:NULL
                                                                  get:NULL
                                                               detail:Nil
                                                                 cell:PSStaticTextCell
                                                                 edit:Nil];
            [spec setProperty:self.modelValues[i] forKey:@"modelValue"];
            [spec setProperty:([self.modelValues[i] isEqualToString:current] ? @(UITableViewCellAccessoryCheckmark) : @(UITableViewCellAccessoryNone)) forKey:@"accessory"];
            [list addObject:spec];
        }
        _specifiers = list;
    }
    return _specifiers;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    NSString *val = [spec propertyForKey:@"modelValue"];
    if (val.length > 0) {
        SiriAISetPref(self.prefKey, val);
        [self reloadSpecifiers];
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    NSString *val = [spec propertyForKey:@"modelValue"];
    if (val.length > 0) {
        NSString *current = SiriAIPrefString(self.prefKey, self.defaultVal);
        cell.accessoryType = [val isEqualToString:current] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    }
    return cell;
}

@end

// MARK: - Subpage: OpenRouter ALL Models (Live Fetch + Fallback)
@interface SiriAIOpenRouterAllModelsController : PSListController
@property (nonatomic, strong) NSArray<NSString *> *modelValues;
@property (nonatomic, strong) NSArray<NSString *> *modelTitles;
@property (nonatomic, assign) BOOL loadedLive;
@end

@implementation SiriAIOpenRouterAllModelsController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"OpenRouter Models";
    [self fetchAllOpenRouterModels];
}

- (void)loadFallbackList {
    self.modelValues = @[@"openai/gpt-4o-mini", @"openai/gpt-4.1-mini", @"anthropic/claude-3.5-haiku", @"google/gemini-3.6-flash", @"meta-llama/llama-3.3-70b-instruct:free", @"deepseek/deepseek-chat", @"mistralai/mistral-small-3.1-24b-instruct:free"];
    self.modelTitles = @[@"GPT-4o mini", @"GPT-4.1 mini", @"Claude 3.5 Haiku", @"Gemini 3.6 Flash", @"Llama 3.3 70B (Free)", @"DeepSeek Chat", @"Mistral Small 3.1 (Free)"];
}

- (void)fetchAllOpenRouterModels {
    NSURL *url = [NSURL URLWithString:@"https://openrouter.ai/api/v1/models"];
    [[[NSURLSession sharedSession] dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error || !data) return;
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![json isKindOfClass:[NSDictionary class]]) return;
        NSArray *arr = json[@"data"];
        if (![arr isKindOfClass:[NSArray class]] || arr.count == 0) return;

        NSMutableArray *vals = [NSMutableArray array];
        NSMutableArray *titles = [NSMutableArray array];
        for (id item in arr) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSString *mid = item[@"id"];
            NSString *name = item[@"name"] ?: mid;
            if (![mid isKindOfClass:[NSString class]] || mid.length == 0) continue;

            BOOL isFree = [mid hasSuffix:@":free"];
            NSDictionary *pricing = item[@"pricing"];
            if ([pricing isKindOfClass:[NSDictionary class]]) {
                id p = pricing[@"prompt"];
                id c = pricing[@"completion"];
                if (([p isKindOfClass:[NSString class]] && [p doubleValue] == 0.0) &&
                    ([c isKindOfClass:[NSString class]] && [c doubleValue] == 0.0)) {
                    isFree = YES;
                }
            }
            NSString *display = isFree && ![name containsString:@"(Free)"] && ![name containsString:@"(free)"]
                ? [NSString stringWithFormat:@"%@ (Free)", name]
                : name;
            [vals addObject:mid];
            [titles addObject:display];
        }

        if (vals.count > 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                self.modelValues = vals;
                self.modelTitles = titles;
                self.loadedLive = YES;
                _specifiers = nil;
                [self reloadSpecifiers];
            });
        }
    }] resume];
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        if (!self.modelValues) [self loadFallbackList];
        NSMutableArray *list = [NSMutableArray array];
        NSString *hdr = self.loadedLive
            ? [NSString stringWithFormat:@"All OpenRouter Models (%lu)", (unsigned long)self.modelValues.count]
            : @"OpenRouter Models (Loading all...)";
        [list addObject:[PSSpecifier groupSpecifierWithName:hdr]];

        NSString *current = SiriAIPrefString(@"openrouterModel", @"openai/gpt-4o-mini");
        for (NSUInteger i = 0; i < self.modelValues.count; i++) {
            PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:self.modelTitles[i]
                                                               target:self
                                                                  set:NULL
                                                                  get:NULL
                                                               detail:Nil
                                                                 cell:PSStaticTextCell
                                                                 edit:Nil];
            [spec setProperty:self.modelValues[i] forKey:@"modelValue"];
            [spec setProperty:([self.modelValues[i] isEqualToString:current] ? @(UITableViewCellAccessoryCheckmark) : @(UITableViewCellAccessoryNone)) forKey:@"accessory"];
            [list addObject:spec];
        }
        _specifiers = list;
    }
    return _specifiers;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    NSString *val = [spec propertyForKey:@"modelValue"];
    if (val.length > 0) {
        SiriAISetPref(@"openrouterModel", val);
        [self reloadSpecifiers];
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    NSString *val = [spec propertyForKey:@"modelValue"];
    if (val.length > 0) {
        NSString *current = SiriAIPrefString(@"openrouterModel", @"openai/gpt-4o-mini");
        cell.accessoryType = [val isEqualToString:current] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    }
    return cell;
}

@end

// MARK: - Subpage: Model Selection (All Providers)
@interface SiriAIModelSelectionController : PSListController
@end

@implementation SiriAIModelSelectionController

- (NSArray *)specifiers {
    if (!_specifiers) {
        self.title = @"Model Selection";
        NSMutableArray *list = [NSMutableArray array];
        [list addObject:[PSSpecifier groupSpecifierWithName:@"Choose Provider Models"]];

        PSSpecifier *gem = [PSSpecifier preferenceSpecifierNamed:@"Gemini Models" target:self set:NULL get:NULL detail:Nil cell:PSLinkCell edit:Nil];
        gem->action = @selector(openGeminiModels);
        [list addObject:gem];

        PSSpecifier *gpt = [PSSpecifier preferenceSpecifierNamed:@"ChatGPT Models (Paid) (beta)" target:self set:NULL get:NULL detail:Nil cell:PSLinkCell edit:Nil];
        gpt->action = @selector(openChatGPTModels);
        [list addObject:gpt];

        PSSpecifier *orSpec = [PSSpecifier preferenceSpecifierNamed:@"OpenRouter Models (beta)" target:self set:NULL get:NULL detail:Nil cell:PSLinkCell edit:Nil];
        orSpec->action = @selector(openOpenRouterModels);
        [list addObject:orSpec];

        _specifiers = list;
    }
    return _specifiers;
}

- (void)openGeminiModels {
    SiriAIVersionPickerController *vc = [[SiriAIVersionPickerController alloc] init];
    vc.pageTitle = @"Gemini Models";
    vc.prefKey = @"geminiModel";
    vc.defaultVal = @"gemini-3.5-flash";
    vc.modelValues = @[@"gemini-4-carbon", @"gemini-4-neon", @"gemini-4-hydrogen", @"gemini-3.8-flash", @"gemini-3.7-flash", @"gemini-3.6-flash", @"gemini-3.5-flash", @"gemini-3.5-flash-lite", @"gemini-3.1-pro", @"gemini-3.1-flash-lite"];
    vc.modelTitles = @[@"Gemini 4 Carbon", @"Gemini 4 Neon", @"Gemini 4 Hydrogen", @"Gemini 3.8 Flash", @"Gemini 3.7 Flash", @"Gemini 3.6 Flash", @"Gemini 3.5 Flash", @"Gemini 3.5 Flash Lite", @"Gemini 3.1 Pro (Preview)", @"Gemini 3.1 Flash Lite"];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)openChatGPTModels {
    SiriAIVersionPickerController *vc = [[SiriAIVersionPickerController alloc] init];
    vc.pageTitle = @"ChatGPT Models";
    vc.prefKey = @"chatgptModel";
    vc.defaultVal = @"gpt-4.1-mini";
    vc.modelValues = @[@"gpt-4.1-nano", @"gpt-4.1-mini", @"gpt-4.1", @"gpt-4o-mini", @"gpt-4o"];
    vc.modelTitles = @[@"GPT-4.1 nano (Paid) (beta)", @"GPT-4.1 mini (Paid) (beta)", @"GPT-4.1 (Paid) (beta)", @"GPT-4o mini (Paid) (beta)", @"GPT-4o (Paid) (beta)"];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)openOpenRouterModels {
    [self.navigationController pushViewController:[[SiriAIOpenRouterAllModelsController alloc] init] animated:YES];
}

@end

// MARK: - Subpage: Online AI Settings
@interface SiriAIOnlineAISettingsController : PSListController
@end

@implementation SiriAIOnlineAISettingsController

- (NSArray *)specifiers {
    if (!_specifiers) {
        self.title = @"AI Settings (Online)";
        NSMutableArray *list = [NSMutableArray array];

        PSSpecifier *grp = [PSSpecifier groupSpecifierWithName:@"Online Provider & Thinking"];
        [grp setProperty:@"Switch provider, Thinking Level (Gemini), API keys, or models." forKey:@"footerText"];
        [list addObject:grp];

        PSSpecifier *seg = [PSSpecifier preferenceSpecifierNamed:@"Provider" target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:) detail:Nil cell:PSSegmentCell edit:Nil];
        [seg setProperty:@"apiProvider" forKey:@"key"];
        [seg setProperty:@0 forKey:@"default"];
        [seg setValues:@[@0, @1, @2] titles:@[@"Gemini", @"ChatGPT (beta)", @"OpenRouter (beta)"]];
        [list addObject:seg];

        PSSpecifier *think = [PSSpecifier preferenceSpecifierNamed:@"Thinking Level (Gemini)" target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:) detail:NSClassFromString(@"PSListItemsController") cell:PSLinkListCell edit:Nil];
        [think setProperty:@"geminiThinking" forKey:@"key"];
        [think setProperty:@"LOW" forKey:@"default"];
        [think setValues:@[@"OFF", @"LOW", @"MEDIUM", @"HIGH"] titles:@[@"Off", @"Low", @"Medium", @"High"]];
        [list addObject:think];

        PSSpecifier *cellToggle = [PSSpecifier preferenceSpecifierNamed:@"Allow Cellular Data" target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:) detail:Nil cell:PSSwitchCell edit:Nil];
        [cellToggle setProperty:@"allowCellular" forKey:@"key"];
        [cellToggle setProperty:@YES forKey:@"default"];
        [list addObject:cellToggle];

        [list addObject:[PSSpecifier groupSpecifierWithName:@"Models"]];

        PSSpecifier *gem = [PSSpecifier preferenceSpecifierNamed:@"Gemini Models" target:self set:NULL get:NULL detail:Nil cell:PSLinkCell edit:Nil];
        gem->action = @selector(openGeminiModels);
        [list addObject:gem];

        PSSpecifier *gpt = [PSSpecifier preferenceSpecifierNamed:@"ChatGPT Models (Paid) (beta)" target:self set:NULL get:NULL detail:Nil cell:PSLinkCell edit:Nil];
        gpt->action = @selector(openChatGPTModels);
        [list addObject:gpt];

        PSSpecifier *orSpec = [PSSpecifier preferenceSpecifierNamed:@"OpenRouter Models (beta)" target:self set:NULL get:NULL detail:Nil cell:PSLinkCell edit:Nil];
        orSpec->action = @selector(openOpenRouterModels);
        [list addObject:orSpec];

        [list addObject:[PSSpecifier groupSpecifierWithName:@"API Keys"]];

        PSSpecifier *gKey = [PSSpecifier preferenceSpecifierNamed:@"Gemini Key" target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:) detail:Nil cell:PSSecureEditTextCell edit:Nil];
        [gKey setProperty:@"geminiAPIKey" forKey:@"key"];
        [list addObject:gKey];

        PSSpecifier *oKey = [PSSpecifier preferenceSpecifierNamed:@"OpenAI Key" target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:) detail:Nil cell:PSSecureEditTextCell edit:Nil];
        [oKey setProperty:@"openaiAPIKey" forKey:@"key"];
        [list addObject:oKey];

        PSSpecifier *rKey = [PSSpecifier preferenceSpecifierNamed:@"OpenRouter Key" target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:) detail:Nil cell:PSSecureEditTextCell edit:Nil];
        [rKey setProperty:@"openrouterAPIKey" forKey:@"key"];
        [list addObject:rKey];

        _specifiers = list;
    }
    return _specifiers;
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsDomain);
    CFPropertyListRef val = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)kPrefsDomain);
    return val ? (__bridge_transfer id)val : [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    SiriAISetPref([specifier propertyForKey:@"key"], value);
}

- (void)openGeminiModels {
    SiriAIVersionPickerController *vc = [[SiriAIVersionPickerController alloc] init];
    vc.pageTitle = @"Gemini Models";
    vc.prefKey = @"geminiModel";
    vc.defaultVal = @"gemini-3.5-flash";
    vc.modelValues = @[@"gemini-4-carbon", @"gemini-4-neon", @"gemini-4-hydrogen", @"gemini-3.8-flash", @"gemini-3.7-flash", @"gemini-3.6-flash", @"gemini-3.5-flash", @"gemini-3.5-flash-lite", @"gemini-3.1-pro", @"gemini-3.1-flash-lite"];
    vc.modelTitles = @[@"Gemini 4 Carbon", @"Gemini 4 Neon", @"Gemini 4 Hydrogen", @"Gemini 3.8 Flash", @"Gemini 3.7 Flash", @"Gemini 3.6 Flash", @"Gemini 3.5 Flash", @"Gemini 3.5 Flash Lite", @"Gemini 3.1 Pro (Preview)", @"Gemini 3.1 Flash Lite"];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)openChatGPTModels {
    SiriAIVersionPickerController *vc = [[SiriAIVersionPickerController alloc] init];
    vc.pageTitle = @"ChatGPT Models";
    vc.prefKey = @"chatgptModel";
    vc.defaultVal = @"gpt-4.1-mini";
    vc.modelValues = @[@"gpt-4.1-nano", @"gpt-4.1-mini", @"gpt-4.1", @"gpt-4o-mini", @"gpt-4o"];
    vc.modelTitles = @[@"GPT-4.1 nano (Paid) (beta)", @"GPT-4.1 mini (Paid) (beta)", @"GPT-4.1 (Paid) (beta)", @"GPT-4o mini (Paid) (beta)", @"GPT-4o (Paid) (beta)"];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)openOpenRouterModels {
    [self.navigationController pushViewController:[[SiriAIOpenRouterAllModelsController alloc] init] animated:YES];
}

@end

// MARK: - Subpage: Local AI (beta)
@interface SiriAILocalAIController : PSListController <NSURLSessionDownloadDelegate>
@property (nonatomic, strong) NSURLSession *downloadSession;
@property (nonatomic, strong) NSString *activeFilename;
@property (nonatomic, strong) UIAlertController *progressAlert;
@end

@implementation SiriAILocalAIController

- (NSArray *)specifiers {
    if (!_specifiers) {
        self.title = @"Local AI Settings";
        NSMutableArray *list = [NSMutableArray array];

        PSSpecifier *grp = [PSSpecifier groupSpecifierWithName:@"A10+ On-Device AI"];
        [grp setProperty:@"On iPhone 7 / 7 Plus (A10), low-RAM mode (-c 512 -t 2) is used automatically." forKey:@"footerText"];
        [list addObject:grp];

        PSSpecifier *toggle = [PSSpecifier preferenceSpecifierNamed:@"Always Use Local AI" target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:) detail:Nil cell:PSSwitchCell edit:Nil];
        [toggle setProperty:@"useLocalAI" forKey:@"key"];
        [toggle setProperty:@NO forKey:@"default"];
        if (!SiriAIIsA10OrNewer()) [toggle setProperty:@NO forKey:@"enabled"];
        [list addObject:toggle];

        PSSpecifier *modelSpec = [PSSpecifier preferenceSpecifierNamed:@"Local Model Library" target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:) detail:NSClassFromString(@"PSListItemsController") cell:PSLinkListCell edit:Nil];
        [modelSpec setProperty:@"localModel" forKey:@"key"];
        [modelSpec setProperty:@"smollm2-135m-q4" forKey:@"default"];
        [modelSpec setValues:@[@"smollm2-135m-q4", @"smollm2-135m-q8", @"smollm2-360m-q2", @"gemma-3-270m-q2", @"gemma-3-270m-iq4xs", @"gemma-3-270m-q3", @"gemma-3-270m-q4", @"smollm2-360m-q4", @"gemma-3-270m-q8", @"qwen2.5-0.5b-q4", @"gemma-3-1b-q4", @"gemma-3-1b-q8", @"gemma-2-2b-iq3", @"gemma-2-2b-q4", @"gemma-2-2b-q5"]
                      titles:@[@"SmolLM2 135M Q4_K_M (105 MB) — Ultra Light", @"SmolLM2 135M Q8_0 (145 MB)", @"SmolLM2 360M Q2_K (~220 MB)", @"Gemma 3 270M Q2_K (237 MB)", @"Gemma 3 270M IQ4_XS (241 MB)", @"Gemma 3 270M Q3_K_M (242 MB)", @"Gemma 3 270M Q4_K_M (253 MB) — A10 Best", @"SmolLM2 360M Q4_K_M (271 MB)", @"Gemma 3 270M Q8_0 (292 MB)", @"Qwen2.5 0.5B Q4_K_M (491 MB)", @"Gemma 3 1B Q4_K_M (~800 MB)", @"Gemma 3 1B Q8_0 (1.07 GB)", @"Gemma 2 2B IQ3_M (1.39 GB)", @"Gemma 2 2B Q4_K_M (1.71 GB)", @"Gemma 2 2B Q5_K_M (1.92 GB)"]];
        [list addObject:modelSpec];

        PSSpecifier *dl = [PSSpecifier preferenceSpecifierNamed:@"Download Selected Model" target:self set:NULL get:NULL detail:Nil cell:PSButtonCell edit:Nil];
        dl->action = @selector(downloadSelectedModel);
        [list addObject:dl];

        PSSpecifier *startBtn = [PSSpecifier preferenceSpecifierNamed:@"Start Local Server" target:self set:NULL get:NULL detail:Nil cell:PSButtonCell edit:Nil];
        startBtn->action = @selector(startServer);
        [list addObject:startBtn];

        PSSpecifier *stopBtn = [PSSpecifier preferenceSpecifierNamed:@"Stop Local Server" target:self set:NULL get:NULL detail:Nil cell:PSButtonCell edit:Nil];
        stopBtn->action = @selector(stopServer);
        [list addObject:stopBtn];

        PSSpecifier *urlCell = [PSSpecifier preferenceSpecifierNamed:@"Local URL" target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:) detail:Nil cell:PSEditTextCell edit:Nil];
        [urlCell setProperty:@"localServerURL" forKey:@"key"];
        [urlCell setProperty:@"http://127.0.0.1:8080/v1/chat/completions" forKey:@"default"];
        [list addObject:urlCell];

        _specifiers = list;
    }
    return _specifiers;
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsDomain);
    CFPropertyListRef val = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)kPrefsDomain);
    return val ? (__bridge_transfer id)val : [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    SiriAISetPref([specifier propertyForKey:@"key"], value);
}

- (void)showAlert:(NSString *)title message:(NSString *)msg {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
    });
}

- (void)downloadSelectedModel {
    NSString *key = SiriAIPrefString(@"localModel", @"smollm2-135m-q4");
    NSDictionary *info = SiriAILocalModelMap()[key];
    if (!info) { [self showAlert:@"Error" message:@"Model not found."]; return; }
    NSString *filename = info[@"filename"];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:kModelsDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *dest = [kModelsDir stringByAppendingPathComponent:filename];
    if ([fm fileExistsAtPath:dest]) { [self showAlert:@"Already Downloaded" message:filename]; return; }

    self.activeFilename = filename;
    self.downloadSession = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration] delegate:self delegateQueue:[NSOperationQueue mainQueue]];
    NSURLSessionDownloadTask *task = [self.downloadSession downloadTaskWithURL:[NSURL URLWithString:info[@"url"]]];
    self.progressAlert = [UIAlertController alertControllerWithTitle:@"Downloading Model" message:[NSString stringWithFormat:@"%@\n0%%", filename] preferredStyle:UIAlertControllerStyleAlert];
    [self.progressAlert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *act) { [task cancel]; }]];
    [self presentViewController:self.progressAlert animated:YES completion:nil];
    [task resume];
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask didWriteData:(int64_t)bytesWritten totalBytesWritten:(int64_t)totalBytesWritten totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    if (totalBytesExpectedToWrite > 0 && self.progressAlert) {
        self.progressAlert.message = [NSString stringWithFormat:@"%@\n%.1f%%", self.activeFilename, (double)totalBytesWritten / (double)totalBytesExpectedToWrite * 100.0];
    }
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask didFinishDownloadingToURL:(NSURL *)location {
    NSString *dest = [kModelsDir stringByAppendingPathComponent:self.activeFilename];
    [[NSFileManager defaultManager] removeItemAtPath:dest error:nil];
    NSError *err = nil;
    [[NSFileManager defaultManager] moveItemAtURL:location toURL:[NSURL fileURLWithPath:dest] error:&err];
    [self.progressAlert dismissViewControllerAnimated:YES completion:^{
        self.progressAlert = nil;
        [self showAlert:(err ? @"Save Failed" : @"Download Complete") message:(err ? err.localizedDescription : self.activeFilename)];
    }];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (error && error.code != NSURLErrorCancelled && self.progressAlert) {
        [self.progressAlert dismissViewControllerAnimated:YES completion:^{
            self.progressAlert = nil;
            [self showAlert:@"Download Failed" message:error.localizedDescription];
        }];
    }
}

- (void)startServer {
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm isExecutableFileAtPath:kLlamaServerBin]) { [self showAlert:@"Binary Missing" message:@"Missing /usr/bin/siriai-llama-server."]; return; }
    NSString *key = SiriAIPrefString(@"localModel", @"smollm2-135m-q4");
    NSDictionary *info = SiriAILocalModelMap()[key];
    NSString *modelPath = [kModelsDir stringByAppendingPathComponent:info[@"filename"] ?: @""];
    if (![fm fileExistsAtPath:modelPath]) { [self showAlert:@"Model Not Found" message:@"Download the selected model first."]; return; }
    SiriAIStopServerSilently();
    BOOL isA10 = SiriAIIsA10();
    const char *args[] = {kLlamaServerBin.UTF8String, "-m", modelPath.UTF8String, "--host", "127.0.0.1", "--port", "8080", "-c", (isA10 ? "512" : "1024"), "-t", (isA10 ? "2" : "4"), NULL};
    pid_t pid = 0;
    int st = posix_spawn(&pid, kLlamaServerBin.UTF8String, NULL, NULL, (char *const *)args, environ);
    if (st == 0 && pid > 0) {
        [[NSString stringWithFormat:@"%d", pid] writeToFile:kServerPIDFile atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [self showAlert:@"Local Server Started" message:[NSString stringWithFormat:@"Model: %@\nMode: %@\nWait 15–30s before asking.", info[@"filename"], isA10 ? @"A10 Low-RAM (-c 512 -t 2)" : @"Standard (-c 1024 -t 4)"]];
    } else {
        [self showAlert:@"Launch Failed" message:[NSString stringWithFormat:@"posix_spawn returned %d", st]];
    }
}

- (void)stopServer {
    SiriAIStopServerSilently();
    [self showAlert:@"Stopped" message:@"siriai-llama-server has been stopped."];
}

@end

// MARK: - Subpage: Voices
@interface SiriAIVoicesController : PSListController <NSURLSessionDownloadDelegate>
@property (nonatomic, strong) NSURLSession *downloadSession;
@property (nonatomic, strong) UIAlertController *progressAlert;
@end

@implementation SiriAIVoicesController

- (NSArray *)specifiers {
    if (!_specifiers) {
        self.title = @"Voices";
        NSMutableArray *list = [NSMutableArray array];

        [list addObject:[PSSpecifier groupSpecifierWithName:@"Response Voice"]];
        PSSpecifier *voiceSpec = [PSSpecifier preferenceSpecifierNamed:@"Voice" target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:) detail:NSClassFromString(@"PSListItemsController") cell:PSLinkListCell edit:Nil];
        [voiceSpec setProperty:@"selectedVoice" forKey:@"key"];
        [voiceSpec setProperty:@"default" forKey:@"default"];
        NSMutableArray *values = [NSMutableArray arrayWithObjects:@"default", @"preset_bright", @"preset_deep", @"preset_fast", nil];
        NSMutableArray *titles = [NSMutableArray arrayWithObjects:@"Default", @"Voice 1 (Bright)", @"Voice 2 (Deep)", @"Voice 3 (Fast)", nil];
        for (AVSpeechSynthesisVoice *v in [AVSpeechSynthesisVoice speechVoices]) {
            if ([v.language hasPrefix:@"en"] && v.identifier.length > 0) {
                [values addObject:v.identifier];
                [titles addObject:[NSString stringWithFormat:@"%@ [%@]%@", v.name ?: v.identifier, v.language, (v.quality == AVSpeechSynthesisVoiceQualityEnhanced ? @" (Enhanced)" : @"")]];
            }
        }
        [voiceSpec setValues:values titles:titles];
        [list addObject:voiceSpec];

        PSSpecifier *grp = [PSSpecifier groupSpecifierWithName:@"Offline Voice Input (whisper.cpp)"];
        [grp setProperty:@"Downloads ggml-tiny.en-q5_1.bin (32.2 MB) for offline microphone input inside SiriAI." forKey:@"footerText"];
        [list addObject:grp];

        PSSpecifier *dl = [PSSpecifier preferenceSpecifierNamed:@"Download Offline Voice Model (32 MB)" target:self set:NULL get:NULL detail:Nil cell:PSButtonCell edit:Nil];
        dl->action = @selector(downloadWhisper);
        [list addObject:dl];

        _specifiers = list;
    }
    return _specifiers;
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsDomain);
    CFPropertyListRef val = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)kPrefsDomain);
    return val ? (__bridge_transfer id)val : [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    SiriAISetPref([specifier propertyForKey:@"key"], value);
}

- (void)downloadWhisper {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:kModelsDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *dest = [kModelsDir stringByAppendingPathComponent:kWhisperModelFile];
    if ([fm fileExistsAtPath:dest]) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Already Downloaded" message:kWhisperModelFile preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }
    self.downloadSession = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration] delegate:self delegateQueue:[NSOperationQueue mainQueue]];
    NSURLSessionDownloadTask *task = [self.downloadSession downloadTaskWithURL:[NSURL URLWithString:kWhisperModelURL]];
    self.progressAlert = [UIAlertController alertControllerWithTitle:@"Downloading Voice Model" message:@"0%" preferredStyle:UIAlertControllerStyleAlert];
    [self.progressAlert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *act) { [task cancel]; }]];
    [self presentViewController:self.progressAlert animated:YES completion:nil];
    [task resume];
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask didWriteData:(int64_t)bytesWritten totalBytesWritten:(int64_t)totalBytesWritten totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    if (totalBytesExpectedToWrite > 0 && self.progressAlert) {
        self.progressAlert.message = [NSString stringWithFormat:@"%.1f%%", (double)totalBytesWritten / (double)totalBytesExpectedToWrite * 100.0];
    }
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask didFinishDownloadingToURL:(NSURL *)location {
    NSString *dest = [kModelsDir stringByAppendingPathComponent:kWhisperModelFile];
    [[NSFileManager defaultManager] removeItemAtPath:dest error:nil];
    NSError *err = nil;
    [[NSFileManager defaultManager] moveItemAtURL:location toURL:[NSURL fileURLWithPath:dest] error:&err];
    [self.progressAlert dismissViewControllerAnimated:YES completion:^{
        self.progressAlert = nil;
        UIAlertController *a = [UIAlertController alertControllerWithTitle:(err ? @"Save Failed" : @"Download Complete") message:(err ? err.localizedDescription : kWhisperModelFile) preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
    }];
}

@end

// MARK: - Custom Siri Orb + Frosted Glass Chat Controller (Online + Offline + AI Settings tab)
@interface SiriAIOrbChatViewController : UIViewController <UITextFieldDelegate, AVSpeechSynthesizerDelegate>
@property (nonatomic, strong) UIView *orbView;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UILabel *replyLabel;
@property (nonatomic, strong) UITextField *inputField;
@property (nonatomic, strong) AVSpeechSynthesizer *synthesizer;
@property (nonatomic, strong) AVAudioRecorder *audioRecorder;
@property (nonatomic, strong) UIButton *micButton;
@property (nonatomic, assign) BOOL isRecording;
@end

@implementation SiriAIOrbChatViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.04 green:0.04 blue:0.08 alpha:1.0];
    self.title = @"SiriAI";

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"AI Settings" style:UIBarButtonItemStylePlain target:self action:@selector(openAISettingsTapped)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Done" style:UIBarButtonItemStyleDone target:self action:@selector(dismissSelf)];

    self.orbView = [[UIView alloc] init];
    self.orbView.layer.cornerRadius = 56;
    self.orbView.layer.masksToBounds = YES;
    self.orbView.translatesAutoresizingMaskIntoConstraints = NO;
    CAGradientLayer *grad = [CAGradientLayer layer];
    grad.frame = CGRectMake(0, 0, 112, 112);
    grad.colors = @[
        (id)[UIColor colorWithRed:0.18 green:0.82 blue:1.0 alpha:1.0].CGColor,
        (id)[UIColor colorWithRed:0.55 green:0.25 blue:1.0 alpha:1.0].CGColor,
        (id)[UIColor colorWithRed:1.0 green:0.28 blue:0.65 alpha:1.0].CGColor
    ];
    grad.startPoint = CGPointMake(0, 0);
    grad.endPoint = CGPointMake(1, 1);
    [self.orbView.layer addSublayer:grad];
    [self.view addSubview:self.orbView];
    [self startOrbAnimation];

    self.statusLabel = [[UILabel alloc] init];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.75];
    self.statusLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    self.statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.statusLabel];

    UIVisualEffectView *card = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark]];
    card.layer.cornerRadius = 22;
    card.layer.masksToBounds = YES;
    card.layer.borderWidth = 0.6;
    card.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:card];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [card.contentView addSubview:scroll];

    self.replyLabel = [[UILabel alloc] init];
    self.replyLabel.text = @"Ask anything below. Tap AI Settings at the top to switch models, thinking level, or Local AI.";
    self.replyLabel.textColor = [UIColor whiteColor];
    self.replyLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightRegular];
    self.replyLabel.numberOfLines = 0;
    self.replyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:self.replyLabel];

    UIView *inputBar = [[UIView alloc] init];
    inputBar.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    inputBar.layer.cornerRadius = 22;
    inputBar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:inputBar];

    self.inputField = [[UITextField alloc] init];
    self.inputField.textColor = [UIColor whiteColor];
    self.inputField.attributedPlaceholder = [[NSAttributedString alloc] initWithString:@"Ask SiriAI..." attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:1 alpha:0.5]}];
    self.inputField.returnKeyType = UIReturnKeySend;
    self.inputField.delegate = self;
    self.inputField.translatesAutoresizingMaskIntoConstraints = NO;
    [inputBar addSubview:self.inputField];

    self.micButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.micButton setTitle:@"Mic" forState:UIControlStateNormal];
    [self.micButton setTitleColor:[UIColor systemCyanColor] forState:UIControlStateNormal];
    self.micButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    [self.micButton addTarget:self action:@selector(toggleMic) forControlEvents:UIControlEventTouchUpInside];
    self.micButton.translatesAutoresizingMaskIntoConstraints = NO;
    [inputBar addSubview:self.micButton];

    UIButton *sendBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [sendBtn setTitle:@"Send" forState:UIControlStateNormal];
    [sendBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    sendBtn.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
    [sendBtn addTarget:self action:@selector(sendTapped) forControlEvents:UIControlEventTouchUpInside];
    sendBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [inputBar addSubview:sendBtn];

    [NSLayoutConstraint activateConstraints:@[
        [self.orbView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:24],
        [self.orbView.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.orbView.widthAnchor constraintEqualToConstant:112],
        [self.orbView.heightAnchor constraintEqualToConstant:112],

        [self.statusLabel.topAnchor constraintEqualToAnchor:self.orbView.bottomAnchor constant:12],
        [self.statusLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:20],
        [self.statusLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-20],

        [card.topAnchor constraintEqualToAnchor:self.statusLabel.bottomAnchor constant:20],
        [card.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [card.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [card.bottomAnchor constraintEqualToAnchor:inputBar.topAnchor constant:-16],

        [scroll.topAnchor constraintEqualToAnchor:card.contentView.topAnchor constant:14],
        [scroll.bottomAnchor constraintEqualToAnchor:card.contentView.bottomAnchor constant:-14],
        [scroll.leadingAnchor constraintEqualToAnchor:card.contentView.leadingAnchor constant:16],
        [scroll.trailingAnchor constraintEqualToAnchor:card.contentView.trailingAnchor constant:-16],

        [self.replyLabel.topAnchor constraintEqualToAnchor:scroll.topAnchor],
        [self.replyLabel.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor],
        [self.replyLabel.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
        [self.replyLabel.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
        [self.replyLabel.widthAnchor constraintEqualToAnchor:scroll.widthAnchor],

        [inputBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [inputBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [inputBar.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-14],
        [inputBar.heightAnchor constraintEqualToConstant:46],

        [self.inputField.leadingAnchor constraintEqualToAnchor:inputBar.leadingAnchor constant:16],
        [self.inputField.centerYAnchor constraintEqualToAnchor:inputBar.centerYAnchor],
        [self.inputField.trailingAnchor constraintEqualToAnchor:self.micButton.leadingAnchor constant:-8],

        [self.micButton.trailingAnchor constraintEqualToAnchor:sendBtn.leadingAnchor constant:-10],
        [self.micButton.centerYAnchor constraintEqualToAnchor:inputBar.centerYAnchor],

        [sendBtn.trailingAnchor constraintEqualToAnchor:inputBar.trailingAnchor constant:-14],
        [sendBtn.centerYAnchor constraintEqualToAnchor:inputBar.centerYAnchor],
    ]];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshModeLabel];
}

- (void)openAISettingsTapped {
    if (SiriAIShouldUseLocalNow()) {
        [self.navigationController pushViewController:[[SiriAILocalAIController alloc] init] animated:YES];
    } else {
        [self.navigationController pushViewController:[[SiriAIOnlineAISettingsController alloc] init] animated:YES];
    }
}

- (void)startOrbAnimation {
    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    pulse.fromValue = @(0.94);
    pulse.toValue = @(1.08);
    pulse.duration = 1.4;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [self.orbView.layer addAnimation:pulse forKey:@"pulse"];
}

- (void)refreshModeLabel {
    if (SiriAIShouldUseLocalNow()) {
        self.statusLabel.text = [NSString stringWithFormat:@"Offline / Local AI • %@", SiriAIPrefString(@"localModel", @"smollm2-135m-q4")];
    } else {
        NSInteger p = SiriAIPrefInt(@"apiProvider", 0);
        NSString *pName = (p == 2) ? @"OpenRouter (beta)" : ((p == 1) ? @"ChatGPT (beta)" : @"Gemini");
        self.statusLabel.text = [NSString stringWithFormat:@"Online • %@", pName];
    }
}

- (void)dismissSelf {
    if (self.synthesizer && self.synthesizer.isSpeaking) [self.synthesizer stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    if (self.audioRecorder) { [self.audioRecorder stop]; self.audioRecorder = nil; }
    [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [self sendTapped];
    return YES;
}

- (void)sendTapped {
    NSString *prompt = [self.inputField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (prompt.length == 0) return;
    self.inputField.text = @"";
    [self.inputField resignFirstResponder];
    [self sendPrompt:prompt];
}

- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didFinishSpeechUtterance:(AVSpeechUtterance *)utterance {
    [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
}

- (void)speakText:(NSString *)text {
    if (text.length == 0) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        AVAudioSession *session = [AVAudioSession sharedInstance];
        [session setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionDuckOthers error:nil];
        [session setActive:YES error:nil];
        if (!self.synthesizer) {
            self.synthesizer = [[AVSpeechSynthesizer alloc] init];
            self.synthesizer.delegate = self;
        }
        if (self.synthesizer.isSpeaking) [self.synthesizer stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
        AVSpeechUtterance *u = [AVSpeechUtterance speechUtteranceWithString:text];
        u.rate = 0.50f;
        NSString *selVoice = SiriAIPrefString(@"selectedVoice", @"default");
        if (![selVoice isEqualToString:@"default"] && ![selVoice hasPrefix:@"preset_"]) {
            u.voice = [AVSpeechSynthesisVoice voiceWithIdentifier:selVoice];
        }
        if (!u.voice) {
            for (AVSpeechSynthesisVoice *v in [AVSpeechSynthesisVoice speechVoices]) {
                if ([v.language hasPrefix:@"en"] && v.quality == AVSpeechSynthesisVoiceQualityEnhanced) { u.voice = v; break; }
            }
        }
        if (!u.voice) u.voice = [AVSpeechSynthesisVoice voiceWithLanguage:@"en-US"];
        [self.synthesizer speakUtterance:u];
    });
}

- (void)sendPrompt:(NSString *)prompt {
    [self refreshModeLabel];
    BOOL useLocal = SiriAIShouldUseLocalNow();
    NSInteger provider = SiriAIPrefInt(@"apiProvider", 0);
    self.replyLabel.text = useLocal ? @"Thinking locally..." : @"Thinking...";

    NSURL *url = nil;
    NSMutableURLRequest *req = nil;
    NSDictionary *body = nil;
    BOOL openAIFormat = YES;

    if (useLocal) {
        url = [NSURL URLWithString:SiriAIPrefString(@"localServerURL", @"http://127.0.0.1:8080/v1/chat/completions")];
        if (!url) { self.replyLabel.text = @"Invalid Local URL in Local AI Settings."; return; }
        body = @{
            @"model": SiriAIPrefString(@"localModel", @"smollm2-135m-q4"),
            @"messages": @[@{@"role": @"user", @"content": prompt}],
            @"max_tokens": SiriAIIsA10() ? @80 : @180,
            @"temperature": @0.7,
            @"stream": @NO
        };
        req = [NSMutableURLRequest requestWithURL:url];
    } else if (provider == 2) {
        NSString *key = SiriAIPrefString(@"openrouterAPIKey", @"");
        if (key.length == 0) { self.replyLabel.text = @"Add your OpenRouter API key in AI Settings."; return; }
        url = [NSURL URLWithString:@"https://openrouter.ai/api/v1/chat/completions"];
        body = @{@"model": SiriAIPrefString(@"openrouterModel", @"openai/gpt-4o-mini"), @"messages": @[@{@"role": @"user", @"content": prompt}], @"max_tokens": @300};
        req = [NSMutableURLRequest requestWithURL:url];
        [req setValue:[NSString stringWithFormat:@"Bearer %@", key] forHTTPHeaderField:@"Authorization"];
        [req setValue:@"https://github.com/terenceethan33/siri-ai-for-rootful-ios" forHTTPHeaderField:@"HTTP-Referer"];
        [req setValue:@"SiriAI" forHTTPHeaderField:@"X-Title"];
    } else if (provider == 1) {
        NSString *key = SiriAIPrefString(@"openaiAPIKey", @"");
        if (key.length == 0) { self.replyLabel.text = @"Add your OpenAI API key in AI Settings."; return; }
        url = [NSURL URLWithString:@"https://api.openai.com/v1/chat/completions"];
        body = @{@"model": SiriAIPrefString(@"chatgptModel", @"gpt-4.1-mini"), @"messages": @[@{@"role": @"user", @"content": prompt}], @"max_tokens": @300};
        req = [NSMutableURLRequest requestWithURL:url];
        [req setValue:[NSString stringWithFormat:@"Bearer %@", key] forHTTPHeaderField:@"Authorization"];
    } else {
        openAIFormat = NO;
        NSString *key = SiriAIPrefString(@"geminiAPIKey", @"");
        if (key.length == 0) { self.replyLabel.text = @"Add your Gemini API key in AI Settings."; return; }
        NSString *model = SiriAIPrefString(@"geminiModel", @"gemini-3.5-flash");
        if ([model isEqualToString:@"gemini-3.1-pro"]) model = @"gemini-3.1-pro-preview";
        NSString *think = [SiriAIPrefString(@"geminiThinking", @"LOW") uppercaseString];
        if ([think isEqualToString:@"OFF"]) think = [model hasPrefix:@"gemini-4"] ? @"LOW" : @"MINIMAL";
        NSString *ep = @"https://generativelanguage.googleapis.com/v1beta/models";
        url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/%@:generateContent?key=%@", ep, model, key]];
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
    [[[NSURLSession sessionWithConfiguration:cfg] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error) {
                self.replyLabel.text = useLocal
                    ? [NSString stringWithFormat:@"Local AI error: %@\nTap AI Settings → Start Local Server.", error.localizedDescription]
                    : [NSString stringWithFormat:@"Error: %@", error.localizedDescription];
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
                        if ([msg isKindOfClass:[NSDictionary class]]) {
                            if ([msg[@"content"] isKindOfClass:[NSString class]] && [msg[@"content"] length] > 0) reply = msg[@"content"];
                            else if ([msg[@"reasoning_content"] isKindOfClass:[NSString class]] && [msg[@"reasoning_content"] length] > 0) reply = msg[@"reasoning_content"];
                        }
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
            self.replyLabel.text = reply;
            if (statusCode == 200) [self speakText:reply];
        });
    }] resume];
}

- (void)toggleMic {
    if (self.isRecording) {
        self.isRecording = NO;
        [self.micButton setTitle:@"Mic" forState:UIControlStateNormal];
        [self.audioRecorder stop];
        self.audioRecorder = nil;
        [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
        NSString *whisperModel = [kModelsDir stringByAppendingPathComponent:kWhisperModelFile];
        if ([[NSFileManager defaultManager] isExecutableFileAtPath:kWhisperBin] && [[NSFileManager defaultManager] fileExistsAtPath:whisperModel]) {
            self.replyLabel.text = @"Transcribing offline...";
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
                    const char *args[] = {kWhisperBin.UTF8String, "-m", whisperModel.UTF8String, "-f", kVoiceWAVPath.UTF8String, "-t", threads, "-nt", "--no-prints", NULL};
                    pid_t pid = 0;
                    if (posix_spawn(&pid, kWhisperBin.UTF8String, &actions, NULL, (char *const *)args, environ) == 0) {
                        close(pipefd[1]);
                        NSMutableData *outData = [NSMutableData data];
                        char buf[1024];
                        ssize_t n;
                        while ((n = read(pipefd[0], buf, sizeof(buf))) > 0) [outData appendBytes:buf length:(NSUInteger)n];
                        close(pipefd[0]);
                        int st = 0;
                        waitpid(pid, &st, 0);
                        transcript = [[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding] ?: @"";
                    } else { close(pipefd[0]); close(pipefd[1]); }
                    posix_spawn_file_actions_destroy(&actions);
                }
                transcript = [transcript stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (transcript.length > 0) [self sendPrompt:transcript];
                    else self.replyLabel.text = @"No speech detected. Try again or type below.";
                });
            });
        } else {
            self.replyLabel.text = @"Offline voice needs siriai-whisper-cli and the 32 MB voice model (in Voices).";
        }
        return;
    }

    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session requestRecordPermission:^(BOOL granted) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!granted) { self.replyLabel.text = @"Allow Microphone access for Settings."; return; }
            [session setCategory:AVAudioSessionCategoryPlayAndRecord error:nil];
            [session setActive:YES error:nil];
            NSDictionary *settings = @{AVFormatIDKey: @(kAudioFormatLinearPCM), AVSampleRateKey: @16000.0, AVNumberOfChannelsKey: @1, AVLinearPCMBitDepthKey: @16, AVLinearPCMIsFloatKey: @NO, AVLinearPCMIsBigEndianKey: @NO};
            [[NSFileManager defaultManager] removeItemAtPath:kVoiceWAVPath error:nil];
            NSError *err = nil;
            self.audioRecorder = [[AVAudioRecorder alloc] initWithURL:[NSURL fileURLWithPath:kVoiceWAVPath] settings:settings error:&err];
            if (!err && [self.audioRecorder record]) {
                self.isRecording = YES;
                [self.micButton setTitle:@"Stop" forState:UIControlStateNormal];
                self.replyLabel.text = @"Listening offline... tap Stop when done.";
            } else {
                self.replyLabel.text = err.localizedDescription ?: @"Could not start microphone.";
            }
        });
    }];
}

@end

// MARK: - Main Controller
@interface SiriAIRootListController : PSListController
@property (nonatomic, strong) NSMutableDictionary<NSString *, PSSpecifier *> *cachedSpecifiers;
@end

@implementation SiriAIRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
        self.cachedSpecifiers = [NSMutableDictionary dictionary];
        for (PSSpecifier *spec in _specifiers) {
            NSString *specID = [spec propertyForKey:@"id"];
            if (specID.length > 0) self.cachedSpecifiers[specID] = spec;
        }
        [self updateDynamicVisibilityAnimated:NO];
    }
    return _specifiers;
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsDomain);
    NSString *key = [specifier propertyForKey:@"key"];
    if (key.length == 0) return [specifier propertyForKey:@"default"];
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)kPrefsDomain);
    return value ? (__bridge_transfer id)value : [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    SiriAISetPref(key, value);
    if ([key isEqualToString:@"apiProvider"]) [self updateDynamicVisibilityAnimated:YES];
}

- (void)updateDynamicVisibilityAnimated:(BOOL)animated {
    NSInteger provider = SiriAIPrefInt(@"apiProvider", 0);
    PSSpecifier *anchor = self.cachedSpecifiers[@"APIProvider"];
    if (!anchor) return;

    NSArray *allIDs = @[@"GeminiAPIKey", @"GeminiThinking", @"OpenAIAPIKey", @"OpenRouterAPIKey"];
    NSArray *showIDs = (provider == 2) ? @[@"OpenRouterAPIKey"] : ((provider == 1) ? @[@"OpenAIAPIKey"] : @[@"GeminiAPIKey", @"GeminiThinking"]);

    NSMutableArray *toRemove = [NSMutableArray array];
    NSMutableArray *toInsert = [NSMutableArray array];
    for (NSString *specID in allIDs) {
        PSSpecifier *spec = self.cachedSpecifiers[specID];
        if (!spec) continue;
        BOOL shouldShow = [showIDs containsObject:specID];
        BOOL showing = [_specifiers containsObject:spec];
        if (!shouldShow && showing) [toRemove addObject:spec];
        if (shouldShow && !showing) [toInsert addObject:spec];
    }
    if (toRemove.count > 0) [self removeContiguousSpecifiers:toRemove animated:animated];
    if (toInsert.count > 0) [self insertContiguousSpecifiers:toInsert afterSpecifier:anchor animated:animated];
}

- (void)openLocalAISubpage {
    [self.navigationController pushViewController:[[SiriAILocalAIController alloc] init] animated:YES];
}

- (void)openVoicesSubpage {
    [self.navigationController pushViewController:[[SiriAIVoicesController alloc] init] animated:YES];
}

- (void)openModelSelectionSubpage {
    [self.navigationController pushViewController:[[SiriAIModelSelectionController alloc] init] animated:YES];
}

- (void)openOrbChat {
    SiriAIOrbChatViewController *chat = [[SiriAIOrbChatViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:chat];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)respringDevice {
    SiriAIStopServerSilently();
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
