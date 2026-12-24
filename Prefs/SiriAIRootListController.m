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

@interface PSSpecifier (SiriAIPrivate)
- (void)setValues:(NSArray *)values titles:(NSArray *)titles;
@end

static NSString *const kSiriAIPrefsPath = @"/var/mobile/Library/Preferences/com.terenceethan33.siriai.plist";
static NSString *const kSiriAIModelsDir = @"/var/mobile/Library/Application Support/SiriAI/models";
static NSString *const kSiriAILlamaServerPath = @"/usr/bin/siriai-llama-server";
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
                    if ([name isEqualToString:@"en0"]) {
                        wifi = YES;
                        break;
                    }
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
                    if ([name hasPrefix:@"pdp_ip"]) {
                        cell = YES;
                        break;
                    }
                }
            }
            temp = temp->ifa_next;
        }
        freeifaddrs(interfaces);
    }
    return cell;
}

static BOOL SiriAIShouldUseOnlineAI(void) {
    BOOL alwaysLocal = [SiriAIPrefValue(@"alwaysLocalAI", @NO) boolValue];
    if (alwaysLocal) return NO;
    if (SiriAIIsOnWiFi()) return YES;
    BOOL allowCell = [SiriAIPrefValue(@"allowCellularData", @YES) boolValue];
    if (allowCell && SiriAIIsOnCellular()) return YES;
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

static NSArray<NSDictionary *> *SiriAIGeminiModelsList(void) {
    return @[
        @{@"id": @"gemini-4-hydrogen", @"title": @"Gemini 4 Hydrogen"},
        @{@"id": @"gemini-4-carbon", @"title": @"Gemini 4 Carbon"},
        @{@"id": @"gemini-3.1-pro-preview", @"title": @"Gemini 3.1 Pro Preview"},
        @{@"id": @"gemini-3.1-flash-lite-preview", @"title": @"Gemini 3.1 Flash Lite"},
        @{@"id": @"gemini-3.0-pro", @"title": @"Gemini 3.0 Pro"},
        @{@"id": @"gemini-3.0-flash", @"title": @"Gemini 3.0 Flash"},
        @{@"id": @"gemini-2.5-pro", @"title": @"Gemini 2.5 Pro"},
        @{@"id": @"gemini-2.5-flash", @"title": @"Gemini 2.5 Flash"},
        @{@"id": @"gemini-2.5-flash-lite", @"title": @"Gemini 2.5 Flash Lite"},
        @{@"id": @"gemini-2.0-flash", @"title": @"Gemini 2.0 Flash"}
    ];
}

static NSArray<NSDictionary *> *SiriAIChatGPTModelsList(void) {
    return @[
        @{@"id": @"gpt-4.1", @"title": @"GPT-4.1 (Paid) (beta)"},
        @{@"id": @"gpt-4.1-mini", @"title": @"GPT-4.1 Mini (Paid) (beta)"},
        @{@"id": @"gpt-4o", @"title": @"GPT-4o (Paid) (beta)"},
        @{@"id": @"gpt-4o-mini", @"title": @"GPT-4o Mini (Paid) (beta)"},
        @{@"id": @"o4-mini", @"title": @"o4-mini (Paid) (beta)"}
    ];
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

#pragma mark - Gemini Models Controller

@interface SiriAIGeminiModelsController : UITableViewController
@property (nonatomic, strong) NSArray<NSDictionary *> *models;
@property (nonatomic, copy) NSString *selectedId;
@end

@implementation SiriAIGeminiModelsController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Gemini Models";
    self.models = SiriAIGeminiModelsList();
    NSString *saved = SiriAIPrefValue(@"geminiModel", @"gemini-2.5-flash");
    self.selectedId = [saved isKindOfClass:[NSString class]] ? saved : @"gemini-2.5-flash";
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.models.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"GemCell"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"GemCell"];
    NSDictionary *m = self.models[indexPath.row];
    cell.textLabel.text = m[@"title"];
    cell.detailTextLabel.text = m[@"id"];
    cell.accessoryType = [m[@"id"] isEqualToString:self.selectedId] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    self.selectedId = self.models[indexPath.row][@"id"];
    SiriAISetPrefValue(@"geminiModel", self.selectedId);
    SiriAISetPrefValue(@"provider", @"gemini");
    [self.tableView reloadData];
}
@end

#pragma mark - ChatGPT Models Controller

@interface SiriAIChatGPTModelsController : UITableViewController
@property (nonatomic, strong) NSArray<NSDictionary *> *models;
@property (nonatomic, copy) NSString *selectedId;
@end

@implementation SiriAIChatGPTModelsController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"ChatGPT Models";
    self.models = SiriAIChatGPTModelsList();
    NSString *saved = SiriAIPrefValue(@"openaiModel", @"gpt-4o-mini");
    self.selectedId = [saved isKindOfClass:[NSString class]] ? saved : @"gpt-4o-mini";
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.models.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"GPTCell"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"GPTCell"];
    NSDictionary *m = self.models[indexPath.row];
    cell.textLabel.text = m[@"title"];
    cell.detailTextLabel.text = m[@"id"];
    cell.accessoryType = [m[@"id"] isEqualToString:self.selectedId] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    self.selectedId = self.models[indexPath.row][@"id"];
    SiriAISetPrefValue(@"openaiModel", self.selectedId);
    SiriAISetPrefValue(@"provider", @"openai");
    [self.tableView reloadData];
}
@end

#pragma mark - OpenRouter All Models Controller (Searchable + Tappable)

@interface SiriAIOpenRouterAllModelsController : UITableViewController <UISearchResultsUpdating>
@property (nonatomic, strong) NSArray<NSDictionary *> *allModels;
@property (nonatomic, strong) NSArray<NSDictionary *> *filteredModels;
@property (nonatomic, strong) UISearchController *searchController;
@property (nonatomic, copy) NSString *selectedModelId;
@end

@implementation SiriAIOpenRouterAllModelsController

- (NSArray<NSDictionary *> *)fallbackModels {
    return @[
        @{@"id": @"openrouter/auto", @"name": @"Auto Router (OpenRouter)", @"free": @NO},
        @{@"id": @"google/gemma-3-27b-it:free", @"name": @"Gemma 3 27B (Free)", @"free": @YES},
        @{@"id": @"meta-llama/llama-3.3-70b-instruct:free", @"name": @"Llama 3.3 70B (Free)", @"free": @YES},
        @{@"id": @"deepseek/deepseek-r1:free", @"name": @"DeepSeek R1 (Free)", @"free": @YES},
        @{@"id": @"qwen/qwen3-32b:free", @"name": @"Qwen 3 32B (Free)", @"free": @YES},
        @{@"id": @"google/gemini-2.5-flash", @"name": @"Gemini 2.5 Flash", @"free": @NO},
        @{@"id": @"openai/gpt-4o-mini", @"name": @"GPT-4o Mini", @"free": @NO},
        @{@"id": @"anthropic/claude-3.5-sonnet", @"name": @"Claude 3.5 Sonnet", @"free": @NO}
    ];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"OpenRouter Models (beta)";

    NSString *saved = SiriAIPrefValue(@"openrouterModel", @"openrouter/auto");
    self.selectedModelId = ([saved isKindOfClass:[NSString class]] && saved.length > 0) ? saved : @"openrouter/auto";

    self.allModels = [self fallbackModels];
    self.filteredModels = self.allModels;

    self.searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    self.searchController.searchResultsUpdater = self;
    self.searchController.obscuresBackgroundDuringPresentation = NO;
    self.searchController.searchBar.placeholder = @"Search OpenRouter models...";
    self.navigationItem.searchController = self.searchController;
    self.definesPresentationContext = YES;

    [self fetchLiveModels];
}

- (void)fetchLiveModels {
    NSURL *url = [NSURL URLWithString:@"https://openrouter.ai/api/v1/models"];
    if (!url) return;

    __weak typeof(self) weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error || !data) return;
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSArray *items = [json isKindOfClass:[NSDictionary class]] ? json[@"data"] : nil;
        if (![items isKindOfClass:[NSArray class]] || items.count == 0) return;

        NSMutableArray<NSDictionary *> *parsed = [NSMutableArray array];
        for (NSDictionary *item in items) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSString *modelId = item[@"id"];
            if (![modelId isKindOfClass:[NSString class]] || modelId.length == 0) continue;

            NSString *name = [item[@"name"] isKindOfClass:[NSString class]] ? item[@"name"] : modelId;
            BOOL isFree = [modelId hasSuffix:@":free"];
            NSDictionary *pricing = item[@"pricing"];
            if ([pricing isKindOfClass:[NSDictionary class]]) {
                double p = [[NSString stringWithFormat:@"%@", pricing[@"prompt"] ?: @"1"] doubleValue];
                double c = [[NSString stringWithFormat:@"%@", pricing[@"completion"] ?: @"1"] doubleValue];
                if (p == 0.0 && c == 0.0) isFree = YES;
            }

            NSString *display = (isFree && ![name localizedCaseInsensitiveContainsString:@"(Free)"])
                ? [NSString stringWithFormat:@"%@ (Free)", name]
                : name;
            [parsed addObject:@{@"id": modelId, @"name": display, @"free": @(isFree)}];
        }

        [parsed sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            BOOL fa = [a[@"free"] boolValue];
            BOOL fb = [b[@"free"] boolValue];
            if (fa != fb) return fa ? NSOrderedAscending : NSOrderedDescending;
            return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
        }];

        dispatch_async(dispatch_get_main_queue(), ^{
            if (parsed.count > 0) {
                weakSelf.allModels = parsed;
                [weakSelf updateSearchResultsForSearchController:weakSelf.searchController];
            }
        });
    }] resume];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    NSString *query = [searchController.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (query.length == 0) {
        self.filteredModels = self.allModels;
    } else {
        NSMutableArray *matches = [NSMutableArray array];
        for (NSDictionary *m in self.allModels) {
            if ([m[@"name"] localizedCaseInsensitiveContainsString:query] ||
                [m[@"id"] localizedCaseInsensitiveContainsString:query]) {
                [matches addObject:m];
            }
        }
        self.filteredModels = matches;
    }
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.filteredModels.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ORCell"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"ORCell"];
    NSDictionary *m = self.filteredModels[indexPath.row];
    cell.textLabel.text = m[@"name"];
    cell.detailTextLabel.text = m[@"id"];
    cell.textLabel.textColor = [UIColor labelColor];
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.userInteractionEnabled = YES;
    cell.textLabel.enabled = YES;
    cell.accessoryType = [m[@"id"] isEqualToString:self.selectedModelId] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    self.selectedModelId = self.filteredModels[indexPath.row][@"id"];
    SiriAISetPrefValue(@"openrouterModel", self.selectedModelId);
    SiriAISetPrefValue(@"provider", @"openrouter");
    [self.tableView reloadData];
}

@end

#pragma mark - Model Selection Controller

@interface SiriAIModelSelectionController : PSListController
@end

@implementation SiriAIModelSelectionController

- (NSArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *specs = [NSMutableArray array];

        PSSpecifier *grp = [PSSpecifier preferenceSpecifierNamed:@"AI Models" target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [specs addObject:grp];

        PSSpecifier *gem = [PSSpecifier preferenceSpecifierNamed:@"Gemini Models" target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
        gem.buttonAction = @selector(openGeminiModels);
        [gem setProperty:@YES forKey:@"enabled"];
        [specs addObject:gem];

        PSSpecifier *gpt = [PSSpecifier preferenceSpecifierNamed:@"ChatGPT Models" target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
        gpt.buttonAction = @selector(openChatGPTModels);
        [gpt setProperty:@YES forKey:@"enabled"];
        [specs addObject:gpt];

        PSSpecifier *orSpec = [PSSpecifier preferenceSpecifierNamed:@"OpenRouter Models (beta)" target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
        orSpec.buttonAction = @selector(openOpenRouterModels);
        [orSpec setProperty:@YES forKey:@"enabled"];
        [specs addObject:orSpec];

        PSSpecifier *thinkGrp = [PSSpecifier preferenceSpecifierNamed:@"Gemini Thinking Level" target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [specs addObject:thinkGrp];

        PSSpecifier *think = [PSSpecifier preferenceSpecifierNamed:@"Thinking" target:self set:@selector(setThinking:specifier:) get:@selector(getThinking:) detail:nil cell:PSListItemsController ? PSLinkListCell : PSLinkListCell edit:nil];
        [think setProperty:@"geminiThinking" forKey:@"key"];
        [think setProperty:@"LOW" forKey:@"default"];
        [think setValues:@[@"MINIMAL", @"LOW", @"MEDIUM", @"HIGH"] titles:@[@"Minimal", @"Low", @"Medium", @"High"]];
        [specs addObject:think];

        _specifiers = specs;
    }
    return _specifiers;
}

- (void)openGeminiModels {
    [self.navigationController pushViewController:[[SiriAIGeminiModelsController alloc] initWithStyle:UITableViewStyleInsetGrouped] animated:YES];
}

- (void)openChatGPTModels {
    [self.navigationController pushViewController:[[SiriAIChatGPTModelsController alloc] initWithStyle:UITableViewStyleInsetGrouped] animated:YES];
}

- (void)openOpenRouterModels {
    [self.navigationController pushViewController:[[SiriAIOpenRouterAllModelsController alloc] initWithStyle:UITableViewStyleInsetGrouped] animated:YES];
}

- (id)getThinking:(PSSpecifier *)spec {
    return SiriAIPrefValue(@"geminiThinking", @"LOW");
}

- (void)setThinking:(id)value specifier:(PSSpecifier *)spec {
    SiriAISetPrefValue(@"geminiThinking", value);
}

@end

#pragma mark - Local AI Settings Controller

@interface SiriAILocalAISettingsController : PSListController <NSURLSessionDownloadDelegate>
@property (nonatomic, strong) NSDictionary *downloadingModel;
@property (nonatomic, strong) NSURLSessionDownloadTask *downloadTask;
@property (nonatomic, assign) float downloadProgress;
@end

@implementation SiriAILocalAISettingsController

- (NSArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *specs = [NSMutableArray array];

        PSSpecifier *grp = [PSSpecifier preferenceSpecifierNamed:@"Local AI (beta)" target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [specs addObject:grp];

        PSSpecifier *alwaysLocal = [PSSpecifier preferenceSpecifierNamed:@"Always Use Local AI" target:self set:@selector(setBoolPref:specifier:) get:@selector(getBoolPref:) detail:nil cell:PSSwitchCell edit:nil];
        [alwaysLocal setProperty:@"alwaysLocalAI" forKey:@"key"];
        [alwaysLocal setProperty:@NO forKey:@"default"];
        [specs addObject:alwaysLocal];

        PSSpecifier *startBtn = [PSSpecifier preferenceSpecifierNamed:@"Start Local AI Server" target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
        startBtn.buttonAction = @selector(startServer);
        [specs addObject:startBtn];

        PSSpecifier *stopBtn = [PSSpecifier preferenceSpecifierNamed:@"Stop Local AI Server" target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
        stopBtn.buttonAction = @selector(stopServer);
        [specs addObject:stopBtn];

        PSSpecifier *modelsGrp = [PSSpecifier preferenceSpecifierNamed:@"Local Models (.gguf)" target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [specs addObject:modelsGrp];

        NSString *selected = SiriAIPrefValue(@"localModelId", @"smollm2-135m-q4");
        NSFileManager *fm = [NSFileManager defaultManager];

        for (NSDictionary *m in SiriAILocalModelsList()) {
            NSString *path = [kSiriAIModelsDir stringByAppendingPathComponent:m[@"file"]];
            BOOL downloaded = [fm fileExistsAtPath:path];
            BOOL isSelected = [m[@"id"] isEqualToString:selected];
            NSString *prefix = isSelected ? @"✓ " : (downloaded ? @"• " : @"⬇ ");
            NSString *title = [NSString stringWithFormat:@"%@%@", prefix, m[@"title"]];

            PSSpecifier *btn = [PSSpecifier preferenceSpecifierNamed:title target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
            [btn setProperty:m forKey:@"modelDict"];
            [btn setProperty:@YES forKey:@"enabled"];
            btn.buttonAction = @selector(handleLocalModelTap:);
            [specs addObject:btn];
        }

        _specifiers = specs;
    }
    return _specifiers;
}

- (id)getBoolPref:(PSSpecifier *)spec {
    NSString *key = [spec propertyForKey:@"key"];
    return SiriAIPrefValue(key, [spec propertyForKey:@"default"] ?: @NO);
}

- (void)setBoolPref:(id)val specifier:(PSSpecifier *)spec {
    SiriAISetPrefValue([spec propertyForKey:@"key"], val);
}

- (void)handleLocalModelTap:(PSSpecifier *)spec {
    NSDictionary *m = [spec propertyForKey:@"modelDict"];
    if (!m) return;
    NSString *path = [kSiriAIModelsDir stringByAppendingPathComponent:m[@"file"]];
    if ([[NSFileManager defaultManager] fileExistsAtPath:path]) {
        SiriAISetPrefValue(@"localModelId", m[@"id"]);
        SiriAISetPrefValue(@"localModelPath", path);
        SiriAISetPrefValue(@"localURL", kSiriAIDefaultLocalURL);
        [self reloadSpecifiers];
        SiriAIShowAlert(self, @"Model Selected", m[@"title"]);
        return;
    }

    if (self.downloadTask) {
        SiriAIShowAlert(self, @"Download in Progress", @"Wait for the current model download to finish.");
        return;
    }

    SiriAIEnsureModelsDir();
    self.downloadingModel = m;
    NSURL *url = [NSURL URLWithString:m[@"url"]];
    NSURLSession *session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration] delegate:self delegateQueue:[NSOperationQueue mainQueue]];
    self.downloadTask = [session downloadTaskWithURL:url];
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
        SiriAISetPrefValue(@"localModelId", self.downloadingModel[@"id"]);
        SiriAISetPrefValue(@"localModelPath", dest);
        SiriAISetPrefValue(@"localURL", kSiriAIDefaultLocalURL);
        SiriAIShowAlert(self, @"Download Complete", [NSString stringWithFormat:@"Saved %@", self.downloadingModel[@"title"]]);
    } else {
        SiriAIShowAlert(self, @"Save Failed", err.localizedDescription);
    }
    self.downloadTask = nil;
    self.downloadingModel = nil;
    [self reloadSpecifiers];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (error) {
        SiriAIShowAlert(self, @"Download Error", error.localizedDescription);
    }
    self.downloadTask = nil;
    self.downloadingModel = nil;
}

- (void)startServer {
    NSString *modelPath = SiriAIPrefValue(@"localModelPath", nil);
    if (![modelPath isKindOfClass:[NSString class]] || ![[NSFileManager defaultManager] fileExistsAtPath:modelPath]) {
        SiriAIShowAlert(self, @"No Model Selected", @"Download and select a Local AI .gguf model first.");
        return;
    }
    if (![[NSFileManager defaultManager] fileExistsAtPath:kSiriAILlamaServerPath]) {
        SiriAIShowAlert(self, @"Server Missing", @"siriai-llama-server was not found at /usr/bin/siriai-llama-server.");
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
    if (status == 0) {
        SiriAIShowAlert(self, @"Local AI Started", [NSString stringWithFormat:@"Running with -c %s -t %s on 127.0.0.1:8080", ctx, threads]);
    } else {
        SiriAIShowAlert(self, @"Failed to Start", [NSString stringWithFormat:@"posix_spawn returned %d", status]);
    }
}

- (void)stopServer {
    SiriAIStopLlamaServer();
    SiriAIShowAlert(self, @"Local AI Stopped", @"Server process stopped.");
}

@end

#pragma mark - Voices Controller

@interface SiriAIVoicesController : PSListController
@end

@implementation SiriAIVoicesController

- (NSArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *specs = [NSMutableArray array];

        PSSpecifier *grp = [PSSpecifier preferenceSpecifierNamed:@"Response Voice" target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [specs addObject:grp];

        NSMutableArray *values = [NSMutableArray array];
        NSMutableArray *titles = [NSMutableArray array];
        for (AVSpeechSynthesisVoice *v in [AVSpeechSynthesisVoice speechVoices]) {
            if ([v.language hasPrefix:@"en"]) {
                [values addObject:v.identifier];
                [titles addObject:[NSString stringWithFormat:@"%@ (%@)", v.name, v.language]];
            }
        }
        if (values.count > 0) {
            PSSpecifier *voiceSpec = [PSSpecifier preferenceSpecifierNamed:@"Voice" target:self set:@selector(setVoice:specifier:) get:@selector(getVoice:) detail:nil cell:PSLinkListCell edit:nil];
            [voiceSpec setValues:values titles:titles];
            [specs addObject:voiceSpec];
        }

        PSSpecifier *offGrp = [PSSpecifier preferenceSpecifierNamed:@"Offline Speech Model" target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [specs addObject:offGrp];

        NSString *whisperPath = [kSiriAIModelsDir stringByAppendingPathComponent:kSiriAIWhisperFilename];
        BOOL hasWhisper = [[NSFileManager defaultManager] fileExistsAtPath:whisperPath];
        NSString *label = hasWhisper ? @"Offline Voice Model Installed ✓" : @"Download Offline Voice Model (32 MB)";
        PSSpecifier *dl = [PSSpecifier preferenceSpecifierNamed:label target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
        dl.buttonAction = @selector(downloadWhisperModel);
        [dl setProperty:@YES forKey:@"enabled"];
        [specs addObject:dl];

        _specifiers = specs;
    }
    return _specifiers;
}

- (id)getVoice:(PSSpecifier *)spec {
    return SiriAIPrefValue(@"voiceIdentifier", @"");
}

- (void)setVoice:(id)val specifier:(PSSpecifier *)spec {
    SiriAISetPrefValue(@"voiceIdentifier", val);
}

- (void)downloadWhisperModel {
    SiriAIEnsureModelsDir();
    NSURL *url = [NSURL URLWithString:kSiriAIWhisperURL];
    if (!url) return;
    SiriAIShowAlert(self, @"Downloading", @"Downloading Whisper model (32.2 MB)...");
    [[[NSURLSession sharedSession] downloadTaskWithURL:url completionHandler:^(NSURL *location, NSURLResponse *response, NSError *error) {
        if (error || !location) {
            SiriAIShowAlert(self, @"Download Failed", error.localizedDescription ?: @"Unknown error");
            return;
        }
        NSString *dest = [kSiriAIModelsDir stringByAppendingPathComponent:kSiriAIWhisperFilename];
        [[NSFileManager defaultManager] removeItemAtPath:dest error:nil];
        NSError *mvErr = nil;
        [[NSFileManager defaultManager] moveItemAtURL:location toURL:[NSURL fileURLWithPath:dest] error:&mvErr];
        if (!mvErr) {
            dispatch_async(dispatch_get_main_queue(), ^{ [self reloadSpecifiers]; });
            SiriAIShowAlert(self, @"Saved", @"Offline Voice Model is ready.");
        } else {
            SiriAIShowAlert(self, @"Error", mvErr.localizedDescription);
        }
    }] resume];
}

@end

#pragma mark - Orb + Chat UI Controller

@interface SiriAIOrbChatViewController : UIViewController <UITextFieldDelegate>
@property (nonatomic, strong) UIView *orbView;
@property (nonatomic, strong) UILabel *replyLabel;
@property (nonatomic, strong) UITextField *inputField;
@property (nonatomic, strong) UIButton *sendButton;
@property (nonatomic, strong) AVSpeechSynthesizer *synthesizer;
@end

@implementation SiriAIOrbChatViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"SiriAI";
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.synthesizer = [[AVSpeechSynthesizer alloc] init];

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"AI Settings"
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(openContextualAISettings)];

    CGFloat w = self.view.bounds.size.width;
    self.orbView = [[UIView alloc] initWithFrame:CGRectMake((w - 110) / 2.0, 120, 110, 110)];
    self.orbView.layer.cornerRadius = 55;
    self.orbView.backgroundColor = [UIColor systemIndigoColor];
    self.orbView.layer.shadowColor = [UIColor systemPurpleColor].CGColor;
    self.orbView.layer.shadowRadius = 24;
    self.orbView.layer.shadowOpacity = 0.85;
    self.orbView.layer.shadowOffset = CGSizeZero;
    self.orbView.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    [self.view addSubview:self.orbView];
    [self startOrbPulse];

    self.replyLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, 260, w - 40, 220)];
    self.replyLabel.numberOfLines = 0;
    self.replyLabel.textAlignment = NSTextAlignmentCenter;
    self.replyLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightRegular];
    self.replyLabel.text = SiriAIShouldUseOnlineAI() ? @"Online AI ready. Ask anything!" : @"Local AI mode ready (offline).";
    self.replyLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [self.view addSubview:self.replyLabel];

    CGFloat bottomY = self.view.bounds.size.height - 130;
    self.inputField = [[UITextField alloc] initWithFrame:CGRectMake(16, bottomY, w - 108, 44)];
    self.inputField.borderStyle = UITextBorderStyleRoundedRect;
    self.inputField.placeholder = @"Ask SiriAI...";
    self.inputField.delegate = self;
    self.inputField.returnKeyType = UIReturnKeySend;
    self.inputField.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleTopMargin;
    [self.view addSubview:self.inputField];

    self.sendButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.sendButton.frame = CGRectMake(w - 84, bottomY, 68, 44);
    [self.sendButton setTitle:@"Send" forState:UIControlStateNormal];
    self.sendButton.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    self.sendButton.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin;
    [self.sendButton addTarget:self action:@selector(sendTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.sendButton];
}

- (void)startOrbPulse {
    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    pulse.fromValue = @(0.92);
    pulse.toValue = @(1.08);
    pulse.duration = 1.4;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    [self.orbView.layer addAnimation:pulse forKey:@"pulse"];
}

- (void)openContextualAISettings {
    if (SiriAIShouldUseOnlineAI()) {
        SiriAIModelSelectionController *vc = [[SiriAIModelSelectionController alloc] init];
        vc.title = @"AI Settings (Online)";
        [self.navigationController pushViewController:vc animated:YES];
    } else {
        SiriAILocalAISettingsController *vc = [[SiriAILocalAISettingsController alloc] init];
        vc.title = @"Local AI Settings";
        [self.navigationController pushViewController:vc animated:YES];
    }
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
        [self sendLocalRequest:prompt];
        return;
    }

    NSString *provider = SiriAIPrefValue(@"provider", @"gemini");
    if ([provider isEqualToString:@"openrouter"]) {
        [self sendOpenAICompatibleRequest:prompt
                                  urlStr:@"https://openrouter.ai/api/v1/chat/completions"
                                  apiKey:SiriAIPrefValue(@"openrouterApiKey", @"")
                                   model:SiriAIPrefValue(@"openrouterModel", @"openrouter/auto")
                            includeSystem:YES];
    } else if ([provider isEqualToString:@"openai"]) {
        [self sendOpenAICompatibleRequest:prompt
                                  urlStr:@"https://api.openai.com/v1/chat/completions"
                                  apiKey:SiriAIPrefValue(@"openaiApiKey", @"")
                                   model:SiriAIPrefValue(@"openaiModel", @"gpt-4o-mini")
                            includeSystem:YES];
    } else {
        [self sendGeminiRequest:prompt];
    }
}

- (void)sendLocalRequest:(NSString *)prompt {
    NSString *urlStr = SiriAIPrefValue(@"localURL", kSiriAIDefaultLocalURL);
    [self sendOpenAICompatibleRequest:prompt urlStr:urlStr apiKey:@"" model:@"local" includeSystem:NO];
}

- (void)sendOpenAICompatibleRequest:(NSString *)prompt urlStr:(NSString *)urlStr apiKey:(NSString *)apiKey model:(NSString *)model includeSystem:(BOOL)includeSystem {
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        self.replyLabel.text = @"Invalid server URL.";
        return;
    }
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
    if (!includeSystem && SiriAIIsA10OrOlder()) {
        body[@"max_tokens"] = @80;
    }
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
                NSDictionary *msg = choices[0][@"message"];
                if ([msg isKindOfClass:[NSDictionary class]]) {
                    text = msg[@"content"];
                }
            }
            if (!text || text.length == 0) {
                id errObj = [json isKindOfClass:[NSDictionary class]] ? json[@"error"] : nil;
                if ([errObj isKindOfClass:[NSDictionary class]] && errObj[@"message"]) {
                    text = [NSString stringWithFormat:@"Server (HTTP %ld): %@", (long)code, errObj[@"message"]];
                } else {
                    text = [NSString stringWithFormat:@"Empty reply (HTTP %ld)", (long)code];
                }
            }
        } else {
            text = [NSString stringWithFormat:@"Empty reply (HTTP %ld)", (long)code];
        }
        [weakSelf showAndSpeak:text];
    }] resume];
}

- (void)sendGeminiRequest:(NSString *)prompt {
    NSString *key = SiriAIPrefValue(@"geminiApiKey", @"");
    if (![key isKindOfClass:[NSString class]] || key.length == 0) {
        self.replyLabel.text = @"Add your Gemini API key in SiriAI Settings.";
        return;
    }
    NSString *model = SiriAIPrefValue(@"geminiModel", @"gemini-2.5-flash");
    NSString *urlStr = [NSString stringWithFormat:@"https://generativelanguage.googleapis.com/v1beta/models/%@:generateContent?key=%@", model, key];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) return;

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 90;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];

    NSDictionary *body = @{
        @"contents": @[@{@"parts": @[@{@"text": prompt}]}]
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
                if ([parts isKindOfClass:[NSArray class]] && parts.count > 0) {
                    text = parts[0][@"text"];
                }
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
        NSString *vid = SiriAIPrefValue(@"voiceIdentifier", @"");
        if ([vid isKindOfClass:[NSString class]] && vid.length > 0) {
            AVSpeechSynthesisVoice *v = [AVSpeechSynthesisVoice voiceWithIdentifier:vid];
            if (v) u.voice = v;
        }
        [self.synthesizer speakUtterance:u];
    });
}

@end

#pragma mark - Root List Controller

@interface SiriAIRootListController : PSListController
@end

@implementation SiriAIRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        NSArray *loaded = [self loadSpecifiersFromPlistName:@"Root" target:self];
        if (loaded.count > 0) {
            _specifiers = [loaded mutableCopy];
        } else {
            NSMutableArray *specs = [NSMutableArray array];
            PSSpecifier *orb = [PSSpecifier preferenceSpecifierNamed:@"Open SiriAI (Orb + Chat)" target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
            orb.buttonAction = @selector(openOrbChat);
            [specs addObject:orb];

            PSSpecifier *models = [PSSpecifier preferenceSpecifierNamed:@"Model Selection" target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
            models.buttonAction = @selector(openModelSelection);
            [specs addObject:models];

            PSSpecifier *local = [PSSpecifier preferenceSpecifierNamed:@"Local AI Settings" target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
            local.buttonAction = @selector(openLocalAISettings);
            [specs addObject:local];

            PSSpecifier *voices = [PSSpecifier preferenceSpecifierNamed:@"Voices" target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
            voices.buttonAction = @selector(openVoices);
            [specs addObject:voices];

            PSSpecifier *respring = [PSSpecifier preferenceSpecifierNamed:@"Respring" target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
            respring.buttonAction = @selector(respringDevice);
            [specs addObject:respring];

            _specifiers = specs;
        }
    }
    return _specifiers;
}

- (void)openModelSelection {
    [self.navigationController pushViewController:[[SiriAIModelSelectionController alloc] init] animated:YES];
}

- (void)openLocalAISettings {
    [self.navigationController pushViewController:[[SiriAILocalAISettingsController alloc] init] animated:YES];
}

- (void)openVoices {
    [self.navigationController pushViewController:[[SiriAIVoicesController alloc] init] animated:YES];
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
