@interface SiriAIOpenRouterAllModelsController : UITableViewController <UISearchResultsUpdating>
@property (nonatomic, strong) NSArray<NSDictionary *> *allModels;
@property (nonatomic, strong) NSArray<NSDictionary *> *filteredModels;
@property (nonatomic, strong) UISearchController *searchController;
@property (nonatomic, copy) NSString *selectedModelId;
@property (nonatomic, assign) BOOL isLoading;
@end

@implementation SiriAIOpenRouterAllModelsController

- (NSString *)prefsPath {
    return @"/var/mobile/Library/Preferences/com.terenceethan33.siriai.plist";
}

- (NSMutableDictionary *)loadPrefsDict {
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:[self prefsPath]];
    return [d isKindOfClass:[NSDictionary class]] ? [d mutableCopy] : [NSMutableDictionary dictionary];
}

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

    NSMutableDictionary *prefs = [self loadPrefsDict];
    NSString *saved = prefs[@"openrouterModel"];
    self.selectedModelId = [saved isKindOfClass:[NSString class]] && saved.length > 0 ? saved : @"openrouter/auto";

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
    self.isLoading = YES;
    NSURL *url = [NSURL URLWithString:@"https://openrouter.ai/api/v1/models"];
    if (!url) return;

    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error || !data) {
            dispatch_async(dispatch_get_main_queue(), ^{
                weakSelf.isLoading = NO;
            });
            return;
        }

        NSError *jsonError = nil;
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
        NSArray *items = [json isKindOfClass:[NSDictionary class]] ? json[@"data"] : nil;
        if (![items isKindOfClass:[NSArray class]] || items.count == 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                weakSelf.isLoading = NO;
            });
            return;
        }

        NSMutableArray<NSDictionary *> *parsed = [NSMutableArray array];
        for (NSDictionary *item in items) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSString *modelId = item[@"id"];
            if (![modelId isKindOfClass:[NSString class]] || modelId.length == 0) continue;

            NSString *name = [item[@"name"] isKindOfClass:[NSString class]] ? item[@"name"] : modelId;
            BOOL isFree = NO;
            NSDictionary *pricing = item[@"pricing"];
            if ([pricing isKindOfClass:[NSDictionary class]]) {
                NSString *promptPrice = [NSString stringWithFormat:@"%@", pricing[@"prompt"] ?: @"1"];
                NSString *compPrice = [NSString stringWithFormat:@"%@", pricing[@"completion"] ?: @"1"];
                if ([promptPrice doubleValue] == 0.0 && [compPrice doubleValue] == 0.0) {
                    isFree = YES;
                }
            }
            if ([modelId hasSuffix:@":free"]) {
                isFree = YES;
            }

            NSString *display = isFree && ![name localizedCaseInsensitiveContainsString:@"(Free)"]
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
            weakSelf.isLoading = NO;
            if (parsed.count > 0) {
                weakSelf.allModels = parsed;
                [weakSelf updateSearchResultsForSearchController:weakSelf.searchController];
            }
        });
    }];
    [task resume];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    NSString *query = [searchController.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (query.length == 0) {
        self.filteredModels = self.allModels;
    } else {
        NSMutableArray<NSDictionary *> *matches = [NSMutableArray array];
        for (NSDictionary *m in self.allModels) {
            NSString *name = m[@"name"] ?: @"";
            NSString *mid = m[@"id"] ?: @"";
            if ([name localizedCaseInsensitiveContainsString:query] || [mid localizedCaseInsensitiveContainsString:query]) {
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
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ORModelCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"ORModelCell"];
    }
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
    NSDictionary *m = self.filteredModels[indexPath.row];
    NSString *modelId = m[@"id"];
    if (!modelId) return;

    self.selectedModelId = modelId;
    NSMutableDictionary *prefs = [self loadPrefsDict];
    prefs[@"openrouterModel"] = modelId;
    [prefs writeToFile:[self prefsPath] atomically:YES];
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFSTR("com.terenceethan33.siriai/ReloadPrefs"),
        NULL, NULL, YES
    );
    [self.tableView reloadData];
}

@end
