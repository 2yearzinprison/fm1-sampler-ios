// The one screen: full screen landscape SamplerView, the system file picker when the UI asks for a file (the counterpart of SamplerActivity).
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <CoreAudioKit/CoreAudioKit.h>
#import "ViewController.h"
#import "SamplerView.h"
#import "Backend.h"
#import "AudioImport.h"
#import "Diag.h"
#include "Core.h"
#include <algorithm>

// A touch keyboard that sends the same raw FM-1 keys through the sampler's scale/chord mapping.
@interface PianoKeyboardView : UIView
- (void)releaseAllKeys;
@end

@implementation PianoKeyboardView {
    NSMutableArray<UITouch*>* _heldTouches;
    NSMutableArray<NSNumber*>* _heldKeys;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.multipleTouchEnabled = YES;
        _heldTouches = [NSMutableArray array];
        _heldKeys = [NSMutableArray array];
        self.opaque = NO;
        self.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.96];
        self.layer.cornerRadius = 12;
        self.clipsToBounds = YES;
    }
    return self;
}
- (BOOL)isBlack:(int)key {
    const int pc = (53 + key) % 12;
    return pc == 1 || pc == 3 || pc == 6 || pc == 8 || pc == 10;
}
- (int)keyAt:(CGPoint)p {
    const CGFloat whiteW = self.bounds.size.width / 16.0;
    const CGFloat blackW = whiteW * 0.58;
    // Test the raised black keys first, as on a physical piano.
    int whiteBefore = 0;
    for (int k = 0; k < 27; ++k) {
        if ([self isBlack:k]) {
            const CGRect r = CGRectMake(whiteBefore * whiteW - blackW / 2, 0, blackW, self.bounds.size.height * 0.62);
            if (CGRectContainsPoint(r, p)) return k;
        } else ++whiteBefore;
    }
    const int wi = std::min(15, std::max(0, (int)(p.x / whiteW)));
    whiteBefore = 0;
    for (int k = 0; k < 27; ++k) if (![self isBlack:k]) {
        if (whiteBefore++ == wi) return k;
    }
    return -1;
}
- (void)sendKey:(int)key down:(BOOL)down {
    if (key >= 0 && key < 27) Backend.shared.core->keyEvent(53 + key, down);
}
- (void)drawRect:(CGRect)rect {
    CGContextRef c = UIGraphicsGetCurrentContext();
    const CGFloat ww = self.bounds.size.width / 16.0, bh = self.bounds.size.height * 0.62;
    int whiteBefore = 0;
    for (int k = 0; k < 27; ++k) if (![self isBlack:k]) {
        CGRect r = CGRectMake(whiteBefore * ww, 0, ww, self.bounds.size.height);
        UIColor* color = [_heldKeys containsObject:@(k)] ? [UIColor colorWithRed:1 green:0.38 blue:0.08 alpha:1] : UIColor.whiteColor;
        CGContextSetFillColorWithColor(c, color.CGColor);
        CGContextFillRect(c, r);
        CGContextSetStrokeColorWithColor(c, [UIColor colorWithWhite:0.18 alpha:1].CGColor);
        CGContextSetLineWidth(c, 1);
        CGContextStrokeRect(c, r);
        ++whiteBefore;
    }
    const CGFloat bw = ww * 0.58;
    whiteBefore = 0;
    for (int k = 0; k < 27; ++k) {
        if ([self isBlack:k]) {
            CGRect r = CGRectMake(whiteBefore * ww - bw / 2, 0, bw, bh);
            UIColor* color = [_heldKeys containsObject:@(k)] ? [UIColor colorWithRed:1 green:0.38 blue:0.08 alpha:1] : [UIColor colorWithWhite:0.08 alpha:1];
            UIBezierPath* path = [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:2];
            [color setFill]; [path fill];
        } else ++whiteBefore;
    }
}
- (void)updateTouch:(UITouch*)touch {
    const int next = [self keyAt:[touch locationInView:self]];
    NSUInteger index = [_heldTouches indexOfObjectIdenticalTo:touch];
    if (index != NSNotFound && _heldKeys[index].intValue == next) return;
    if (index != NSNotFound) {
        [self sendKey:_heldKeys[index].intValue down:NO];
        [_heldTouches removeObjectAtIndex:index];
        [_heldKeys removeObjectAtIndex:index];
    }
    if (next >= 0) {
        [_heldTouches addObject:touch];
        [_heldKeys addObject:@(next)];
        [self sendKey:next down:YES];
    }
    [self setNeedsDisplay];
}
- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event { for (UITouch* t in touches) [self updateTouch:t]; }
- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event { for (UITouch* t in touches) [self updateTouch:t]; }
- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    for (UITouch* t in touches) {
        NSUInteger index = [_heldTouches indexOfObjectIdenticalTo:t];
        if (index != NSNotFound) {
            [self sendKey:_heldKeys[index].intValue down:NO];
            [_heldTouches removeObjectAtIndex:index];
            [_heldKeys removeObjectAtIndex:index];
        }
    }
    [self setNeedsDisplay];
}
- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event { [self touchesEnded:touches withEvent:event]; }
- (void)releaseAllKeys {
    for (NSNumber* key in _heldKeys) [self sendKey:key.intValue down:NO];
    [_heldTouches removeAllObjects];
    [_heldKeys removeAllObjects];
    [self setNeedsDisplay];
}
@end

@interface ViewController () <UIDocumentPickerDelegate>
@end

@implementation ViewController {
    SamplerView* _view;
    PianoKeyboardView* _keyboard;
    UIButton* _keyboardButton;
}

- (void)loadView {
    _view = [[SamplerView alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.view = _view;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    Backend* b = Backend.shared;
    __weak ViewController* weak = self;
    b.onFileRequest = ^{ [weak pickFile]; };
    b.onBluetoothRequest = ^{ [weak pairBluetooth]; };
    b.onMicDenied = ^{ [weak explainMicDenied]; };
    _keyboard = [[PianoKeyboardView alloc] initWithFrame:CGRectZero];
    _keyboard.translatesAutoresizingMaskIntoConstraints = NO;
    _keyboard.hidden = YES;
    [self.view addSubview:_keyboard];
    _keyboardButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _keyboardButton.translatesAutoresizingMaskIntoConstraints = NO;
    _keyboardButton.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    _keyboardButton.tintColor = UIColor.whiteColor;
    _keyboardButton.backgroundColor = [UIColor colorWithWhite:0.12 alpha:0.92];
    _keyboardButton.layer.cornerRadius = 8;
    _keyboardButton.layer.borderWidth = 1;
    _keyboardButton.layer.borderColor = [UIColor colorWithWhite:0.48 alpha:1].CGColor;
    [_keyboardButton setTitle:@"KEYS" forState:UIControlStateNormal];
    [_keyboardButton addTarget:self action:@selector(toggleKeyboard) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_keyboardButton];
    UILayoutGuide* safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_keyboard.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:8],
        [_keyboard.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-8],
        [_keyboard.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8],
        [_keyboard.heightAnchor constraintEqualToAnchor:safe.heightAnchor multiplier:0.44],
        [_keyboardButton.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [_keyboardButton.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],
        [_keyboardButton.widthAnchor constraintEqualToConstant:72],
        [_keyboardButton.heightAnchor constraintEqualToConstant:38]
    ]];
    [b start];
    [_view startAnimating];
    // diagnostics: FM1_IMPORT=<a.m4a,b.aif,...> imports Documents/import/<file> one after the other, as if picked (tests the decoder on the phone)
    if (NSString* list = diagValue(@"FM1_IMPORT")) {
        NSArray* files = [list componentsSeparatedByString:@","];
        for (NSUInteger i = 0; i < files.count; i++) {
            NSURL* u = [NSURL fileURLWithPath:[[b.dataDir stringByAppendingPathComponent:@"import"] stringByAppendingPathComponent:files[i]]];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((4 + 3 * i) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self importURL:u removeAfter:NO]; });
        }
    }
}

- (void)toggleKeyboard {
    _keyboard.hidden = !_keyboard.hidden;
    if (_keyboard.hidden) [_keyboard releaseAllKeys];
    [_keyboardButton setTitle:_keyboard.hidden ? @"KEYS" : @"DONE" forState:UIControlStateNormal];
}

- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures { return UIRectEdgeAll; }   // the timeline sits at the bottom edge: drags there scrub the tape
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }

- (void)pickFile {
    if (self.presentedViewController) return;
    NSMutableArray<UTType*>* types = [NSMutableArray arrayWithObject:UTTypeAudio];
    UTType* ogg = [UTType typeWithFilenameExtension:@"ogg"]; if (ogg) [types addObject:ogg];
    UIDocumentPickerViewController* p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
    p.delegate = self;
    p.allowsMultipleSelection = NO;
    [self presentViewController:p animated:YES completion:nil];
}

// Apple's Bluetooth MIDI panel: it scans for Bluetooth MIDI devices (an FM-1 running RemoteFM1 advertises as "FM-1 XXXX") and
// connects the one tapped; CoreMIDI then has it as a port, MidiLink takes it as the FM-1 and the RemoteFM1 bridge finds it by HELLO.
- (void)pairBluetooth {
    if (self.presentedViewController) return;
    CABTMIDICentralViewController* c = [[CABTMIDICentralViewController alloc] init];
    c.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(closePresented)];
    UINavigationController* n = [[UINavigationController alloc] initWithRootViewController:c];
    n.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:n animated:YES completion:nil];
}
// The microphone was refused (or switched off later): a take cannot hear anything. A plain alert with the way to the Settings page of the app.
- (void)explainMicDenied {
    if (self.presentedViewController) return;
    UIAlertController* a = [UIAlertController alertControllerWithTitle:@"Microphone access is off"
        message:@"FM1 Sampler needs the microphone to record samples and loops. Turn it on in Settings, then come back."
        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Not now" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"Open Settings" style:UIAlertActionStyleDefault handler:^(UIAlertAction*) {
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:UIApplicationOpenSettingsURLString] options:@{} completionHandler:nil];
    }]];
    [self presentViewController:a animated:YES completion:nil];
}
- (void)closePresented { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)documentPicker:(UIDocumentPickerViewController*)controller didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
    if (urls.firstObject) [self importURL:urls.firstObject removeAfter:YES];
}

- (void)importURL:(NSURL*)url removeAfter:(BOOL)remove {
    Backend* b = Backend.shared;
    b.core->say("READING THE FILE...");
    NSString* dir = b.dataDir;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{   // decoding can take a moment: off the main thread
        NSError* e = nil;
        const CFTimeInterval t0 = CACurrentMediaTime();
        NSString* out = [AudioImport importURL:url toDir:dir error:&e];
        if (remove) [NSFileManager.defaultManager removeItemAtURL:url error:nil];   // the picker's copy in our tmp/
        fm1log("import %s: %s (%.0f ms)", url.lastPathComponent.UTF8String, out ? out.lastPathComponent.UTF8String : e.localizedDescription.UTF8String, (CACurrentMediaTime() - t0) * 1000);
        if (out) b.core->importFile(out.UTF8String);
        else b.core->say("CANNOT READ THIS FILE");
    });
}
@end
