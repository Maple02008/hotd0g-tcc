#import "RootViewController.h"
#import "HDExtra.h"
#import "HDLog.h"
#import "HDStatusBar.h"
#import "HDTCC.h"
#import "LogViewController.h"

#pragma mark - App 选择器

@class HDAppPicker;

@protocol HDAppPickerDelegate <NSObject>
- (void)appPicker:(HDAppPicker *)picker didPickBundleID:(NSString *)bundleID;
@end

@interface HDAppPicker : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, weak) id<HDAppPickerDelegate> delegate;
@end

@interface HDAppPicker ()
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) NSArray<NSDictionary *> *all;
@property (nonatomic, strong) NSArray<NSDictionary *> *shown;
@property (nonatomic, strong) NSString *filter;
@end

@implementation HDAppPicker

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"选择 App";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.filter = @"";

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:@"手动输入" style:UIBarButtonItemStylePlain
               target:self action:@selector(manualEntry)];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                             target:self action:@selector(close)];

    UITextField *search = [[UITextField alloc] initWithFrame:CGRectMake(16, 8, self.view.bounds.size.width - 32, 36)];
    search.borderStyle = UITextBorderStyleRoundedRect;
    search.placeholder = @"按 Bundle ID 过滤";
    search.autocapitalizationType = UITextAutocapitalizationTypeNone;
    search.autocorrectionType = UITextAutocorrectionTypeNo;
    search.clearButtonMode = UITextFieldViewModeWhileEditing;
    [search addTarget:self action:@selector(searchChanged:) forControlEvents:UIControlEventEditingChanged];

    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 52)];
    [header addSubview:search];

    UITableView *table = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStylePlain];
    table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    table.dataSource = self;
    table.delegate = self;
    table.tableHeaderView = header;
    table.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:table];
    self.table = table;

    [self reload];
}

- (void)reload {
    self.table.userInteractionEnabled = NO;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<NSDictionary *> *apps = hd_installed_apps();
        dispatch_async(dispatch_get_main_queue(), ^{
            self.all = apps;
            self.table.userInteractionEnabled = YES;
            [self applyFilter];
            [HDLog log:@"[picker] 共 %lu 个 App", (unsigned long)apps.count];
        });
    });
}

- (void)applyFilter {
    NSString *f = self.filter.lowercaseString;
    if (f.length == 0) {
        self.shown = self.all;
    } else {
        NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
        for (NSDictionary *a in self.all) {
            if ([a[@"bundleID"] lowercaseString].length &&
                [[a[@"bundleID"] lowercaseString] containsString:f]) {
                [out addObject:a];
            }
        }
        self.shown = out;
    }
    [self.table reloadData];
}

- (void)searchChanged:(UITextField *)tf {
    self.filter = tf.text ?: @"";
    [self applyFilter];
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)manualEntry {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"手动输入 Bundle ID"
                                                              message:@"例如 com.apple.mobilesafari"
                                                       preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"com.example.app";
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        NSString *text = ac.textFields.firstObject.text;
        NSString *trimmed = [text stringByTrimmingCharactersInSet:
                             [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length == 0) return;
        typeof(self) strongSelf = weakSelf;
        [strongSelf.delegate appPicker:strongSelf didPickBundleID:trimmed];
        [strongSelf dismissViewControllerAnimated:YES completion:nil];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.shown.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cellID = @"app";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellID];
    }
    NSDictionary *app = self.shown[(NSUInteger)indexPath.row];
    cell.textLabel.text = app[@"bundleID"];
    cell.textLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    NSString *container = app[@"container"];
    cell.detailTextLabel.text = container.lastPathComponent ?: @"";
    cell.detailTextLabel.font = [UIFont monospacedSystemFontOfSize:9 weight:UIFontWeightLight];
    cell.accessoryType = UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *app = self.shown[(NSUInteger)indexPath.row];
    [self.delegate appPicker:self didPickBundleID:app[@"bundleID"]];
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

#pragma mark - 主界面

typedef NS_ENUM(NSInteger, HDSection) {
    HDSectionTarget = 0,
    HDSectionServices,
    HDSectionStatusBar,
    HDSectionActions,
    HDSectionCount
};

@interface RootViewController () <UITableViewDataSource, UITableViewDelegate, HDAppPickerDelegate>
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) NSString *client;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *svcAllowed;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *sbHidden;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UILabel *headerLabel;
@property (nonatomic, strong) NSDictionary *identity;
@end

@implementation RootViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"hotd0g · TCC";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;

    self.svcAllowed = [NSMutableDictionary dictionary];
    self.sbHidden = [NSMutableDictionary dictionary];
    for (NSString *svc in [HDTCC services]) self.svcAllowed[svc] = @NO;
    for (NSString *kw in [HDStatusBar keywords]) self.sbHidden[kw] = @NO;

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:@"日志" style:UIBarButtonItemStylePlain
               target:self action:@selector(showLogs)];
    UIActivityIndicatorView *spin = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:spin];
    self.spinner = spin;

    UITableView *table = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
    table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    table.dataSource = self;
    table.delegate = self;
    table.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:table];
    self.table = table;

    NSString *version = [NSString stringWithFormat:@"%@ (%@)",
                         [NSBundle mainBundle].infoDictionary[@"CFBundleShortVersionString"] ?: @"1.0",
                         [NSBundle mainBundle].infoDictionary[@"CFBundleVersion"] ?: @"1"];
    self.headerLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 60)];
    self.headerLabel.numberOfLines = 0;
    self.headerLabel.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightLight];
    self.headerLabel.textColor = UIColor.secondaryLabelColor;
    self.headerLabel.text = [NSString stringWithFormat:@"hotd0g · TCC 编辑器 v%@\n正在连接 siriactionsd …", version];
    self.table.tableHeaderView = self.headerLabel;

    [HDLog log:@"[app] 启动，版本 %@", version];
    [self warmUp];
}

- (void)warmUp {
    [self spinners:YES];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [HDTCC prepare];
        NSDictionary *identity = hd_identity() ?: @{};
        dispatch_async(dispatch_get_main_queue(), ^{
            self.identity = identity;
            NSString *dev = identity[@"machine"] ?: @"?";
            NSString *ios = identity[@"os"] ?: @"?";
            NSString *build = identity[@"build"] ?: @"";
            BOOL canWrite = [HDTCC writeAvailable];
            self.headerLabel.text = [NSString stringWithFormat:
                @"hotd0g · TCC 编辑器\n设备 %@ / iOS %@ (%@) / uid %@\nTCC.db 可写：%@",
                dev, ios, build, identity[@"uid"] ?: @"?", canWrite ? @"是" : @"否（走拷贝回写）"];
            [self.table reloadData];
            [self spinners:NO];
        });
    });
}

- (void)spinners:(BOOL)on {
    if (on) {
        [self.spinner startAnimating];
        self.table.userInteractionEnabled = NO;
    } else {
        [self.spinner stopAnimating];
        self.table.userInteractionEnabled = YES;
    }
}

#pragma mark - 长任务

- (void)runBusy:(void (^)(void))work then:(void (^)(void))then {
    [self spinners:YES];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool { if (work) work(); }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (then) then();
            [self spinners:NO];
            [self.table reloadData];
        });
    });
}

#pragma mark - 表格

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return HDSectionCount; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case HDSectionTarget:    return 1;
        case HDSectionServices:  return (NSInteger)[HDTCC services].count;
        case HDSectionStatusBar: return 1;
        case HDSectionActions:   return 8;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case HDSectionTarget:    return @"目标 App";
        case HDSectionServices:  return @"权限管理（写入 TCC.db）";
        case HDSectionStatusBar: return @"状态栏图标";
        case HDSectionActions:   return @"操作";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == HDSectionTarget) {
        return @"先选 App，再打开它对应权限的开关，最后点『应用权限』写库；写入后重启 SpringBoard 生效。";
    }
    if (section == HDSectionStatusBar) {
        NSUInteger n = [HDStatusBar backupCount];
        return [NSString stringWithFormat:@"把图标换成同尺寸透明 PNG。已备份 %lu 个图标，可随时还原。",
                (unsigned long)n];
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *switchID = @"switch";
    static NSString *actionID = @"action";

    if (indexPath.section == HDSectionTarget) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1
                                                      reuseIdentifier:nil];
        cell.textLabel.text = @"App";
        cell.textLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
        cell.detailTextLabel.text = self.client ?: @"点此选择";
        cell.detailTextLabel.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightLight];
        cell.detailTextLabel.textColor = self.client ? UIColor.labelColor : UIColor.secondaryLabelColor;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    if (indexPath.section == HDSectionServices) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:switchID];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:switchID];
            UISwitch *sw = [[UISwitch alloc] init];
            [sw addTarget:self action:@selector(serviceSwitchChanged:) forControlEvents:UIControlEventValueChanged];
            sw.tag = 10000 + indexPath.row;
            cell.accessoryView = sw;
        }
        NSArray<NSArray<NSString *> *> *table = [HDTCC serviceTable];
        NSArray<NSString *> *pair = table[(NSUInteger)indexPath.row];
        cell.textLabel.text = pair.lastObject;
        cell.detailTextLabel.text = pair.firstObject;
        cell.detailTextLabel.font = [UIFont monospacedSystemFontOfSize:8 weight:UIFontWeightLight];
        UISwitch *sw = (UISwitch *)cell.accessoryView;
        sw.tag = 10000 + indexPath.row;
        sw.enabled = (self.client.length > 0);
        sw.on = [self.svcAllowed[pair.firstObject] boolValue];
        return cell;
    }

    if (indexPath.section == HDSectionStatusBar) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:actionID];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:actionID];
        }
        cell.textLabel.text = @"隐藏指定状态栏图标";
        cell.textLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
        cell.detailTextLabel.text = @"wifi / 信号 / 电池…";
        cell.detailTextLabel.font = [UIFont systemFontOfSize:11];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    NSArray<NSString *> *actions = [self actionTitles];
    cell.textLabel.text = actions[(NSUInteger)indexPath.row];
    cell.textLabel.font = [UIFont systemFontOfSize:14];
    cell.textLabel.textColor = UIColor.labelColor;
    cell.accessoryType = UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];

    if (indexPath.section == HDSectionTarget) {
        HDAppPicker *picker = [[HDAppPicker alloc] init];
        picker.delegate = self;
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:picker];
        nav.modalPresentationStyle = UIModalPresentationFullScreen;
        [self presentViewController:nav animated:YES completion:nil];
        return;
    }

    if (indexPath.section == HDSectionStatusBar) {
        [self showStatusBarPicker];
        return;
    }

    if (indexPath.section == HDSectionActions) {
        [self performAction:(NSUInteger)indexPath.row];
    }
}

#pragma mark - 动作

- (NSArray<NSString *> *)actionTitles {
    return @[ @"应用权限（选中的写 2，未选中的写 0）",
              @"备份 TCC.db",
              @"还原 TCC.db 备份",
              @"隐藏选中的状态栏图标",
              @"还原全部状态栏图标",
              @"重启 SpringBoard",
              @"TCC 诊断信息",
              @"运行日志" ];
}

- (void)performAction:(NSUInteger)row {
    switch (row) {
        case 0: [self applyPermissions]; break;
        case 1: [self backupTCC]; break;
        case 2: [self restoreTCC]; break;
        case 3: [self applyStatusBar]; break;
        case 4: [self restoreStatusBar]; break;
        case 5: [self respring]; break;
        case 6: [self diagnostics]; break;
        case 7: [self showLogs]; break;
        default: break;
    }
}

- (void)applyPermissions {
    if (self.client.length == 0) {
        [self toast:@"先选择目标 App"];
        return;
    }
    NSString *client = self.client;
    NSMutableArray<NSString *> *on = [NSMutableArray array];
    NSMutableArray<NSString *> *off = [NSMutableArray array];
    for (NSString *svc in [HDTCC services]) {
        if ([self.svcAllowed[svc] boolValue]) [on addObject:svc];
        else [off addObject:svc];
    }

    __weak typeof(self) weakSelf = self;
    __block NSUInteger okCount = 0, failCount = 0;
    __block NSString *firstError = nil;
    [self runBusy:^{
        [HDTCC prepare];
        [HDTCC backup];
        for (NSString *svc in on) {
            NSDictionary *r = [HDTCC setService:svc client:client allowed:YES];
            BOOL ok = [r[@"ok"] boolValue];
            if (ok) okCount++; else { failCount++; if (!firstError) firstError = [r description]; }
            [HDLog log:@"[apply] %@ %@ allow=%d %@", client, svc, ok, ok ? @"" : r];
        }
        for (NSString *svc in off) {
            NSDictionary *r = [HDTCC setService:svc client:client allowed:NO];
            BOOL ok = [r[@"ok"] boolValue];
            if (ok) okCount++; else { failCount++; if (!firstError) firstError = [r description]; }
            [HDLog log:@"[apply] %@ %@ deny=%d %@", client, svc, ok, ok ? @"" : r];
        }
    } then:^{
        if (![HDTCC writeAvailable]) {
            [weakSelf toast:@"TCC.db 不可写（0 条落库）：先看『诊断』里的 probeDb / entitlements"];
        } else if (failCount > 0) {
            [weakSelf toast:[NSString stringWithFormat:@"写入 %lu 成功 / %lu 失败，重启 SpringBoard 生效",
                             (unsigned long)okCount, (unsigned long)failCount]];
        } else {
            [weakSelf toast:[NSString stringWithFormat:@"已写入 %lu 条（允许 %lu / 拒绝 %lu），重启 SpringBoard 生效",
                             (unsigned long)okCount, (unsigned long)on.count,
                             (unsigned long)off.count]];
        }
    }];
}

- (void)backupTCC {
    __weak typeof(self) weakSelf = self;
    __block NSDictionary *res = nil;
    [self runBusy:^{
        res = [HDTCC backup];
        [HDLog log:@"[backup] %@", res];
    } then:^{
        if ([res[@"ok"] boolValue]) [weakSelf toast:@"TCC.db 已备份到 App 的 Documents/HDTCCBackups"];
        else [weakSelf toast:[NSString stringWithFormat:@"备份失败：%@", res[@"error"] ?: res]];
    }];
}

- (void)restoreTCC {
    __weak typeof(self) weakSelf = self;
    __block NSDictionary *res = nil;
    [self runBusy:^{
        res = [HDTCC restore];
        [HDLog log:@"[restore] %@", res];
    } then:^{
        if ([res[@"ok"] boolValue]) [weakSelf toast:@"已用最近一次备份覆盖 TCC.db，重启 SpringBoard 生效"];
        else [weakSelf toast:[NSString stringWithFormat:@"还原失败：%@", res[@"error"] ?: res]];
    }];
}

- (void)applyStatusBar {
    NSMutableArray<NSString *> *kws = [NSMutableArray array];
    for (NSString *kw in self.sbHidden.allKeys) {
        if ([self.sbHidden[kw] boolValue]) [kws addObject:kw];
    }
    if (kws.count == 0) {
        [self toast:@"先在『状态栏图标』里勾选要隐藏的项"];
        return;
    }
    __weak typeof(self) weakSelf = self;
    __block NSDictionary *hideRes = nil;
    __block NSDictionary *respringRes = nil;
    [self runBusy:^{
        hideRes = [HDStatusBar hideKeywords:kws];
        [HDLog log:@"[statusbar] hide=%@", hideRes];
        if ([hideRes[@"ok"] boolValue]) respringRes = [HDStatusBar respring];
    } then:^{
        if (![hideRes[@"ok"] boolValue]) {
            [weakSelf toast:[NSString stringWithFormat:@"没找到可替换的状态栏 PNG：%@", hideRes[@"error"] ?: @"见日志"]];
        } else if ([respringRes[@"ok"] boolValue]) {
            [weakSelf toast:@"图标已替换为透明图，正在重启 SpringBoard"];
        } else {
            [weakSelf toast:@"图标已替换，但自动 respring 失败——用 TrollStore 里的 Respring 或手动重启桌面"];
        }
    }];
}

- (void)restoreStatusBar {
    __weak typeof(self) weakSelf = self;
    __block NSDictionary *restoreRes = nil;
    __block NSDictionary *respringRes = nil;
    [self runBusy:^{
        restoreRes = [HDStatusBar restoreAll];
        [HDLog log:@"[statusbar] restore=%@", restoreRes];
        if ([restoreRes[@"ok"] boolValue]) respringRes = [HDStatusBar respring];
    } then:^{
        if (![restoreRes[@"ok"] boolValue]) {
            [weakSelf toast:[NSString stringWithFormat:@"还原失败：%@", restoreRes[@"error"] ?: @"见日志"]];
        } else if ([respringRes[@"ok"] boolValue]) {
            [weakSelf toast:@"图标已还原，正在重启 SpringBoard"];
        } else {
            [weakSelf toast:@"图标已还原，但自动 respring 失败——手动重启桌面"];
        }
    }];
}

- (void)respring {
    __weak typeof(self) weakSelf = self;
    __block NSDictionary *res = nil;
    [self runBusy:^{
        res = [HDStatusBar respring];
    } then:^{
        if ([res[@"ok"] boolValue]) [weakSelf toast:@"SpringBoard 重启中…"];
        else [weakSelf toast:@"respring 被拒：用 TrollStore 的 Respring 按钮（日志里有每次尝试的 rc）"];
    }];
}

- (void)diagnostics {
    __block NSDictionary *fetched = nil;
    __weak typeof(self) weakSelf = self;
    [self runBusy:^{
        fetched = [HDTCC diagnostics];
        [HDLog log:@"[diag] %@", fetched];
    } then:^{
        typeof(self) strongSelf = weakSelf;
        NSDictionary *d = fetched ?: @{};
        NSString *msg = [NSString stringWithFormat:
            @"TCC.db：%@\n列数：%lu\naccess 行数：%@\n不同 client：%@\n可写：%@",
            d[@"path"] ?: @"?",
            (unsigned long)[d[@"columns"] count],
            d[@"accessRows"] ?: @"?",
            d[@"clients"] ?: @"?",
            [HDTCC writeAvailable] ? @"是" : @"否"];
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"TCC 诊断"
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [strongSelf presentViewController:ac animated:YES completion:nil];
    }];
}

- (void)showStatusBarPicker {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"选择要隐藏的图标"
                                                                  message:@"应用后自动 respring"
                                                           preferredStyle:UIAlertControllerStyleActionSheet];

    for (NSArray<NSString *> *pair in [HDStatusBar groups]) {
        NSString *kw = pair.firstObject;
        NSString *name = pair.lastObject;
        BOOL on = [self.sbHidden[kw] boolValue];
        NSString *title = [NSString stringWithFormat:@"%@ %@", on ? @"✓" : @"·", name];
        __weak typeof(self) weakSelf = self;
        [sheet addAction:[UIAlertAction actionWithTitle:title
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *a) {
            typeof(self) strongSelf = weakSelf;
            strongSelf.sbHidden[kw] = @(!on);
            [strongSelf.table reloadData];
        }]];
    }

    [sheet addAction:[UIAlertAction actionWithTitle:@"全部取消" style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *a) {
        __weak typeof(self) weakSelf = self;
        typeof(self) strongSelf = weakSelf;
        for (NSString *kw in strongSelf.sbHidden.allKeys) strongSelf.sbHidden[kw] = @NO;
        [strongSelf.table reloadData];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width / 2,
                                                                self.view.bounds.size.height / 2, 1, 1);
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)serviceSwitchChanged:(UISwitch *)sw {
    NSInteger row = sw.tag - 10000;
    NSArray<NSArray<NSString *> *> *table = [HDTCC serviceTable];
    if (row < 0 || row >= (NSInteger)table.count) return;
    NSString *svc = table[(NSUInteger)row].firstObject;
    self.svcAllowed[svc] = @(sw.isOn);
    [HDLog log:@"[ui] %@ = %@", svc, sw.isOn ? @"允许" : @"拒绝"];
}

#pragma mark - 选择器回调

- (void)appPicker:(HDAppPicker *)picker didPickBundleID:(NSString *)bundleID {
    self.client = bundleID;
    [HDLog log:@"[ui] 目标 App → %@", bundleID];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [HDTCC prepare];
        NSDictionary *r = [HDTCC decisionsForClient:bundleID];
        NSMutableDictionary<NSString *, NSNumber *> *states = [NSMutableDictionary dictionary];
        for (NSDictionary *row in r[@"rows"]) {
            states[row[@"service"]] = @([row[@"auth_value"] intValue] == 2);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            NSMutableDictionary *merged = [NSMutableDictionary dictionary];
            for (NSString *svc in [HDTCC services]) merged[svc] = @NO;
            [merged addEntriesFromDictionary:states];
            strongSelf.svcAllowed = merged;
            [strongSelf.table reloadData];
            [HDLog log:@"[ui] 读到 %lu 条既有决策", (unsigned long)[r[@"rows"] count]];
        });
    });
}

- (void)showLogs {
    LogViewController *vc = [[LogViewController alloc] init];
    [self.navigationController pushViewController:vc animated:YES];
}

#pragma mark - 小提示

- (void)toast:(NSString *)message {
    [HDLog log:@"[ui] %@", message];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"提示"
                                                               message:message
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
