//
//  PermissionHandler.m
//  geolocator
//
//  Created by Maurits van Beusekom on 26/06/2020.
//

#import "../include/geolocator_apple/Handlers/PermissionHandler.h"
#import "../include/geolocator_apple/Constants/ErrorCodes.h"

@interface PermissionHandler() <CLLocationManagerDelegate>

@property (strong, nonatomic) CLLocationManager *locationManager;
@property (strong, nonatomic) PermissionConfirmation confirmationHandler;
@property (strong, nonatomic) PermissionError errorHandler;

@end

#if TARGET_OS_OSX
// A new macOS manager can report "not determined" until its first callback,
// even when the app already has permission. Each background check owns its
// delegate so concurrent reads cannot complete a permission request.
API_AVAILABLE(macos(11.0))
@interface GeolocatorAuthorizationReport : NSObject <CLLocationManagerDelegate>
@property (nonatomic) BOOL received;
@end

@implementation GeolocatorAuthorizationReport

- (void)locationManagerDidChangeAuthorization:(CLLocationManager *)manager {
  self.received = YES;
  CFRunLoopStop(CFRunLoopGetCurrent());
}

@end
#endif

@implementation PermissionHandler

- (CLLocationManager *) getLocationManager {
  if (!self.locationManager) {
    self.locationManager = [[CLLocationManager alloc] init];
  }
  
  return self.locationManager;
}

- (CLAuthorizationStatus) checkPermission {
  if (@available(iOS 14.0, macOS 11.0, *)) {
    // Keep background reads separate from the main-thread permission request.
    CLLocationManager *manager = [[CLLocationManager alloc] init];
#if TARGET_OS_OSX
    GeolocatorAuthorizationReport *report = [[GeolocatorAuthorizationReport alloc] init];
    manager.delegate = report;
    // The delegate stops this worker's run loop. Limit the wait if locationd
    // is unavailable, then fall back to the manager's current status.
    if (!report.received) {
      CFRunLoopRunInMode(kCFRunLoopDefaultMode, 5.0, false);
    }
    manager.delegate = nil;
#endif
    return manager.authorizationStatus;
  }

  // The plugin also supports OS versions before the instance property existed.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  return [CLLocationManager authorizationStatus];
#pragma clang diagnostic pop
}

- (void) checkPermissionInBackground:(PermissionConfirmation)completionHandler {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    CLAuthorizationStatus status = [self checkPermission];
    dispatch_async(dispatch_get_main_queue(), ^{
      completionHandler(status);
    });
  });
}

- (void) requestPermission:(PermissionConfirmation)confirmationHandler
              errorHandler:(PermissionError)errorHandler {
  [self checkPermissionInBackground:^(CLAuthorizationStatus authorizationStatus) {
    [self requestPermission:confirmationHandler
               errorHandler:errorHandler
        authorizationStatus:authorizationStatus];
  }];
}

- (void) requestPermission:(PermissionConfirmation)confirmationHandler
              errorHandler:(PermissionError)errorHandler
       authorizationStatus:(CLAuthorizationStatus)authorizationStatus {
  // When we already have permission we don't have to request it again
  if (authorizationStatus != kCLAuthorizationStatusNotDetermined) {
    confirmationHandler(authorizationStatus);
    return;
  }
  
  if (self.confirmationHandler) {
    // Permission request is already running, return immediatly with error
    errorHandler(GeolocatorErrorPermissionRequestInProgress,
                 @"A request for location permissions is already running, please wait for it to complete before doing another request.");
    return;
  }
  
  self.confirmationHandler = confirmationHandler;
  self.errorHandler = errorHandler;
  CLLocationManager *locationManager = [self getLocationManager];
  locationManager.delegate = self;
  
#if TARGET_OS_OSX
  if ([[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSLocationUsageDescription"] != nil) {
    if (@available(macOS 10.15, *)) {
      [locationManager requestAlwaysAuthorization];
    }
  }
#else
  if ([[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSLocationWhenInUseUsageDescription"] != nil) {
    [locationManager requestWhenInUseAuthorization];
  }
#if !BYPASS_PERMISSION_LOCATION_ALWAYS
  else if ([self containsLocationAlwaysDescription]) {
    [locationManager requestAlwaysAuthorization];
  }
#endif
#endif
  else {
    if (self.errorHandler) {
      self.errorHandler(GeolocatorErrorPermissionDefinitionsNotFound,
                        @"Permission definitions not found in the app's Info.plist. Please make sure to "
                        "add either NSLocationWhenInUseUsageDescription or "
                        "NSLocationAlwaysUsageDescription to the app's Info.plist file on iOS. If running on macOS please add NSLocationUsageDescription to the app's Info.plist file.");
    }
    
    [self cleanUp];
    return;
  }
}

#if !BYPASS_PERMISSION_LOCATION_ALWAYS
- (BOOL) containsLocationAlwaysDescription {
  BOOL containsAlwaysDescription = NO;
  if (@available(iOS 11.0, *)) {
    containsAlwaysDescription = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSLocationAlwaysAndWhenInUseUsageDescription"] != nil;
  }
  
  return containsAlwaysDescription
  ? containsAlwaysDescription
  : [[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSLocationAlwaysUsageDescription"] != nil;
}
#endif

- (void) locationManagerDidChangeAuthorization:(CLLocationManager *)manager API_AVAILABLE(ios(14.0), macos(11.0)) {
  [self handleAuthorizationStatus:manager.authorizationStatus];
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-implementations"
- (void) locationManager:(CLLocationManager *)manager didChangeAuthorizationStatus:(CLAuthorizationStatus)status {
  [self handleAuthorizationStatus:status];
}
#pragma clang diagnostic pop

- (void) handleAuthorizationStatus:(CLAuthorizationStatus)status {
  if (status == kCLAuthorizationStatusNotDetermined) {
    return;
  }
  
  if (self.confirmationHandler) {
    self.confirmationHandler(status);
  }
  
  [self cleanUp];
}

- (void) cleanUp {
  self.locationManager = nil;
  self.errorHandler = nil;
  self.confirmationHandler = nil;
}
@end
