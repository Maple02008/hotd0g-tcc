#import "LogViewController.h"
#import "HDLog.h"

@interface LogViewController ()
@property (nonatomic, strong) UITextView *textView;
@end

@implementation LogViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"运行日志";
    self.view.backgroundColor = UIColor.systemBackgroundColor;

    self.navigationItem.rightBarButtonItems = @[
        [[UIBarButtonItem alloc] initWithTitle:@"清空" style:UIBarButtonItemStylePlain
                                        target:self action:@selector(clear)],
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction
                                                      target:self action:@selector(share)]
    ];

    UITextView *tv = [[UITextView alloc] initWithFrame:self.view.bounds];
    tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tv.editable = NO;
    tv.alwaysBounceVertical = YES;
    tv.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    tv.textContainerInset = UIEdgeInsetsMake(8, 8, 16, 8);
    tv.text = [HDLog text];
    [self.view addSubview:tv];
    self.textView = tv;

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(logChanged:)
                                                 name:HDLogDidChangeNotification
                                               object:nil];
    [self scrollToBottom];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)logChanged:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{
        BOOL atBottom = self.textView.contentOffset.y + self.textView.bounds.size.height
                        >= self.textView.contentSize.height - 40;
        self.textView.text = [HDLog text];
        if (atBottom) [self scrollToBottom];
    });
}

- (void)scrollToBottom {
    NSUInteger len = self.textView.text.length;
    if (len == 0) return;
    [self.textView scrollRangeToVisible:NSMakeRange(len - 1, 1)];
}

- (void)clear {
    [HDLog clear];
    self.textView.text = @"";
}

- (void)share {
    UIActivityViewController *vc = [[UIActivityViewController alloc]
        initWithActivityItems:@[ [HDLog text] ?: @"" ] applicationActivities:nil];
    vc.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItems.firstObject;
    [self presentViewController:vc animated:YES completion:nil];
}

@end
