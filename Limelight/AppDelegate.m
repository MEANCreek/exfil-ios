//
//  AppDelegate.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/17/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "AppDelegate.h"
#import "Utils.h"
#import "SWRevealViewController.h"

#if !TARGET_OS_TV
// Exfil: current iOS SDKs refuse to launch apps that don't use the UIScene
// life cycle, so the window is created here instead of by UIMainStoryboardFile.
@interface ExfilSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (strong, nonatomic) UIWindow *window;
@end

@implementation ExfilSceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:[UIWindowScene class]]) {
        return;
    }
    UIWindowScene* windowScene = (UIWindowScene*)scene;
    BOOL pad = windowScene.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPad;
    UIStoryboard* storyboard = [UIStoryboard storyboardWithName:(pad ? @"iPad" : @"iPhone") bundle:nil];

    self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
    [Utils applyExfilThemeToWindow:self.window];
    self.window.rootViewController = [storyboard instantiateInitialViewController];
    ((AppDelegate*)UIApplication.sharedApplication.delegate).window = self.window;
    [self.window makeKeyAndVisible];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(exfilSkinChanged) name:ExfilSkinChangedNotification object:nil];

    UIApplicationShortcutItem* shortcut = connectionOptions.shortcutItem;
    if (shortcut != nil) {
        ((AppDelegate*)UIApplication.sharedApplication.delegate).pcUuidToLoad = (NSString*)[shortcut.userInfo objectForKey:@"UUID"];
    }
}

// A new skin: rebuild the screens so every colour and font follows it,
// cross-fading over a snapshot of the old look, and reopen Settings
- (void) exfilSkinChanged {
    UIWindow* window = self.window;
    if (window == nil) return;
    BOOL pad = window.windowScene.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPad;
    UIStoryboard* storyboard = [UIStoryboard storyboardWithName:(pad ? @"iPad" : @"iPhone") bundle:nil];
    UIView* snapshot = [window snapshotViewAfterScreenUpdates:NO];
    [Utils applyExfilThemeToWindow:window];
    UIViewController* root = [storyboard instantiateInitialViewController];
    window.rootViewController = root;
    if (snapshot != nil) {
        [window addSubview:snapshot];
        [UIView animateWithDuration:0.45 delay:0.05 options:UIViewAnimationOptionCurveEaseInOut animations:^{ snapshot.alpha = 0; }
                         completion:^(BOOL f) { [snapshot removeFromSuperview]; }];
    }
    if ([root isKindOfClass:[SWRevealViewController class]]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [(SWRevealViewController*)root revealToggleAnimated:NO]; });
    }
}

- (void)windowScene:(UIWindowScene *)windowScene performActionForShortcutItem:(UIApplicationShortcutItem *)shortcutItem completionHandler:(void (^)(BOOL))completionHandler {
    AppDelegate* app = (AppDelegate*)UIApplication.sharedApplication.delegate;
    app.pcUuidToLoad = (NSString*)[shortcutItem.userInfo objectForKey:@"UUID"];
    app.shortcutCompletionHandler = completionHandler;
}

- (void)sceneDidEnterBackground:(UIScene *)scene {
    [(AppDelegate*)UIApplication.sharedApplication.delegate saveContext];
}

@end

// Exfil: the external monitor's scene. Its window holds a black view that the
// stream draws into while a stream is running.
NSString* const ExfilExternalDisplayChangedNotification = @"ExfilExternalDisplayChanged";
static UIWindow* ExfilExternalWindow;

@interface ExfilExternalSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (strong, nonatomic) UIWindow *window;
@end

@implementation ExfilExternalSceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:[UIWindowScene class]]) return;
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene*)scene];
    UIViewController* root = [[UIViewController alloc] init];
    root.view.backgroundColor = UIColor.blackColor;
    // Shown until a stream starts (the stream's picture covers it)
    UILabel* idle = [[UILabel alloc] init];
    idle.numberOfLines = 0;
    idle.textAlignment = NSTextAlignmentCenter;
    NSMutableAttributedString* text = [[NSMutableAttributedString alloc] initWithString:@"EXFIL" attributes:@{
        NSFontAttributeName: [Utils exfilFontOfSize:44], NSKernAttributeName: @8, NSForegroundColorAttributeName: [Utils exfilKhaki] }];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"\nStart a stream on your phone and it plays here" attributes:@{
        NSFontAttributeName: [Utils exfilBodyFontOfSize:18], NSForegroundColorAttributeName: [[Utils exfilBone] colorWithAlphaComponent:0.6] }]];
    idle.attributedText = text;
    idle.frame = root.view.bounds;
    idle.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [root.view addSubview:idle];
    self.window.rootViewController = root;
    self.window.hidden = NO;
    ExfilExternalWindow = self.window;
    Log(LOG_I, @"External display connected: %.0fx%.0f", [ExfilExternalDisplay streamSize].width, [ExfilExternalDisplay streamSize].height);
    [[NSNotificationCenter defaultCenter] postNotificationName:ExfilExternalDisplayChangedNotification object:nil];
}

- (void)sceneDidDisconnect:(UIScene *)scene {
    if (ExfilExternalWindow == self.window) ExfilExternalWindow = nil;
    self.window = nil;
    Log(LOG_I, @"External display disconnected");
    [[NSNotificationCenter defaultCenter] postNotificationName:ExfilExternalDisplayChangedNotification object:nil];
}

@end

@implementation ExfilExternalDisplay

+ (UIView*) renderHost {
    return ExfilExternalWindow.rootViewController.view;
}

+ (CGSize) streamSize {
    UIScreen* screen = ExfilExternalWindow.windowScene.screen;
    if (screen == nil) return CGSizeZero;
    CGSize px = screen.currentMode.size;
    if (px.width <= 0) px = CGSizeMake(screen.bounds.size.width * screen.scale, screen.bounds.size.height * screen.scale);
    // Keep within 4K, even numbers for the encoder
    CGFloat k = MIN(1.0, MIN(3840.0 / px.width, 2160.0 / px.height));
    return CGSizeMake(floor(px.width * k / 2) * 2, floor(px.height * k / 2) * 2);
}

+ (int) maxFramesPerSecond {
    UIScreen* screen = ExfilExternalWindow.windowScene.screen;
    return screen != nil ? (int)MAX(30, screen.maximumFramesPerSecond) : 60;
}

@end
#endif

@implementation AppDelegate

@synthesize managedObjectContext = _managedObjectContext;
@synthesize managedObjectModel = _managedObjectModel;
@synthesize persistentStoreCoordinator = _persistentStoreCoordinator;

static NSOperationQueue* mainQueue;

#if TARGET_OS_TV
static NSString* DB_NAME = @"Moonlight_tvOS.bin";
#else
static NSString* DB_NAME = @"Limelight_iOS.sqlite";
#endif

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
#if !TARGET_OS_TV
    [Utils exfilStartNetworkMonitor];
#endif
#if !TARGET_OS_TV
    UIApplicationShortcutItem* shortcut = [launchOptions valueForKey:UIApplicationLaunchOptionsShortcutItemKey];
    if (shortcut != nil) {
        _pcUuidToLoad = (NSString*)[shortcut.userInfo objectForKey:@"UUID"];
    }
#endif
    return YES;
}

#if !TARGET_OS_TV
- (void)application:(UIApplication *)application performActionForShortcutItem:(UIApplicationShortcutItem *)shortcutItem completionHandler:(void (^)(BOOL succeeded))completionHandler {
    _pcUuidToLoad = (NSString*)[shortcutItem.userInfo objectForKey:@"UUID"];
    _shortcutCompletionHandler = completionHandler;
}
#endif

- (void)applicationWillResignActive:(UIApplication *)application
{
    // Sent when the application is about to move from active to inactive state. This can occur for certain types of temporary interruptions (such as an incoming phone call or SMS message) or when the user quits the application and it begins the transition to the background state.
    // Use this method to pause ongoing tasks, disable timers, and throttle down OpenGL ES frame rates. Games should use this method to pause the game.
}

- (void)applicationDidEnterBackground:(UIApplication *)application
{
    // Use this method to release shared resources, save user data, invalidate timers, and store enough application state information to restore your application to its current state in case it is terminated later.
    // If your application supports background execution, this method is called instead of applicationWillTerminate: when the user quits.
}

- (void)applicationWillEnterForeground:(UIApplication *)application
{
    // Called as part of the transition from the background to the inactive state; here you can undo many of the changes made on entering the background.
}

- (void)applicationDidBecomeActive:(UIApplication *)application
{
    // Restart any tasks that were paused (or not yet started) while the application was inactive. If the application was previously in the background, optionally refresh the user interface.
}

- (void)applicationWillTerminate:(UIApplication *)application
{
    // Saves changes in the application's managed object context before the application terminates.
    [self saveContext];
}

- (void)saveContext
{
    NSManagedObjectContext *managedObjectContext = [self managedObjectContext];
    if (managedObjectContext != nil) {
        [managedObjectContext performBlock:^{
            if (![managedObjectContext hasChanges]) {
                return;
            }
            NSError *error = nil;
            if (![managedObjectContext save:&error]) {
                Log(LOG_E, @"Critical database error: %@, %@", error, [error userInfo]);
            }
            
#if TARGET_OS_TV
            NSData* dbData = [NSData dataWithContentsOfURL:[[[[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask] lastObject] URLByAppendingPathComponent:DB_NAME]];
            [[NSUserDefaults standardUserDefaults] setObject:dbData forKey:DB_NAME];
#endif
        }];
    }
}

#pragma mark - Core Data stack

// Returns the managed object context for the application.
// If the context doesn't already exist, it is created and bound to the persistent store coordinator for the application.
- (NSManagedObjectContext *)managedObjectContext
{
    if (_managedObjectContext != nil) {
        return _managedObjectContext;
    }
    
    NSPersistentStoreCoordinator *coordinator = [self persistentStoreCoordinator];
    if (coordinator != nil) {
        _managedObjectContext = [[NSManagedObjectContext alloc] initWithConcurrencyType:NSPrivateQueueConcurrencyType];
        [_managedObjectContext setPersistentStoreCoordinator:coordinator];
    }
    return _managedObjectContext;
}

// Returns the managed object model for the application.
// If the model doesn't already exist, it is created from the application's model.
- (NSManagedObjectModel *)managedObjectModel
{
    if (_managedObjectModel != nil) {
        return _managedObjectModel;
    }
    _managedObjectModel = [NSManagedObjectModel mergedModelFromBundles:nil];
    return _managedObjectModel;
}

// Returns the persistent store coordinator for the application.
// If the coordinator doesn't already exist, it is created and the application's store added to it.
- (NSPersistentStoreCoordinator *)persistentStoreCoordinator
{
    if (_persistentStoreCoordinator != nil) {
        return _persistentStoreCoordinator;
    }
    
    NSError *error = nil;
    _persistentStoreCoordinator = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:[self managedObjectModel]];
    NSDictionary *options = [NSDictionary dictionaryWithObjectsAndKeys:
                             [NSNumber numberWithBool:YES], NSMigratePersistentStoresAutomaticallyOption,
                             [NSNumber numberWithBool:YES], NSInferMappingModelAutomaticallyOption, nil];
    NSString* storeType;
    
#if TARGET_OS_TV
    // Use a binary store for tvOS since we will need exclusive access to the file
    // to serialize into NSUserDefaults.
    storeType = NSBinaryStoreType;
#else
    storeType = NSSQLiteStoreType;
#endif
    
    // We must ensure the persistent store is ready to opened
    [self preparePersistentStore];
    
    if (![_persistentStoreCoordinator addPersistentStoreWithType:storeType configuration:nil URL:[self getStoreURL] options:options error:&error]) {
        // Log the error
        Log(LOG_E, @"Critical database error: %@, %@", error, [error userInfo]);
        
        // Drop the database
        [self dropDatabase];
        
        // Try again
        return [self persistentStoreCoordinator];
    }
    
    return _persistentStoreCoordinator;
}

#pragma mark - Application's Documents directory

// Returns the URL to the application's Documents directory.
- (NSURL *)applicationDocumentsDirectory
{
    return [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
}

- (void) dropDatabase
{
    // Delete the file on disk
    [[NSFileManager defaultManager] removeItemAtURL:[self getStoreURL] error:nil];
    
#if TARGET_OS_TV
    // Also delete the copy in the NSUserDefaults on tvOS
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:DB_NAME];
#endif
}

- (void) preparePersistentStore
{
#if TARGET_OS_TV
    // On tvOS, we may need to inflate the DB from NSUserDefaults
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
    NSString *cacheDirectory = [paths objectAtIndex:0];
    NSString *dbPath = [cacheDirectory stringByAppendingPathComponent:DB_NAME];
    
    // Always prefer the on disk version
    if (![[NSFileManager defaultManager] fileExistsAtPath:dbPath]) {
        // If that is unavailable, inflate it from NSUserDefaults
        NSData* data = [[NSUserDefaults standardUserDefaults] dataForKey:DB_NAME];
        if (data != nil) {
            Log(LOG_I, @"Inflating database from NSUserDefaults");
            [data writeToFile:dbPath atomically:YES];
        }
        else {
            Log(LOG_I, @"No database on disk or in NSUserDefaults");
        }
    }
    else {
        Log(LOG_I, @"Using cached database");
    }
#endif
}

- (NSURL*) getStoreURL {
#if TARGET_OS_TV
    // We use the cache folder to store our database on tvOS
    return [[[[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask] lastObject] URLByAppendingPathComponent:DB_NAME];
#else
    return [[self applicationDocumentsDirectory] URLByAppendingPathComponent:DB_NAME];
#endif
}

@end
