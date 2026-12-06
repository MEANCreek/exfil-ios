//
//  DiscoveryWorker.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/2/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "DiscoveryWorker.h"
#import "Utils.h"
#import "HttpManager.h"
#import "ServerInfoResponse.h"
#import "HttpRequest.h"
#import "DataManager.h"

#include <arpa/inet.h>
#include <netdb.h>

@implementation DiscoveryWorker {
    TemporaryHost* _host;
    NSString* _uniqueId;
}

static const float POLL_RATE = 2.0f; // Poll every 2 seconds

- (id) initWithHost:(TemporaryHost*)host uniqueId:(NSString*)uniqueId {
    self = [super init];
    _host = host;
    _uniqueId = uniqueId;
    return self;
}

- (TemporaryHost*) getHost {
    return _host;
}

- (void)main {
    while (!self.cancelled) {
        [self discoverHost];
        if (!self.cancelled) {
            [NSThread sleepForTimeInterval:POLL_RATE];
        }
    }
}

- (NSArray*) getHostAddressList {
    NSMutableArray *array = [[NSMutableArray alloc] initWithCapacity:3];

    if (_host.localAddress != nil) {
        [array addObject:_host.localAddress];
    }
    if (_host.address != nil) {
        [array addObject:_host.address];
    }
    if (_host.externalAddress != nil) {
        [array addObject:_host.externalAddress];
    }
    if (_host.ipv6Address != nil) {
        [array addObject:_host.ipv6Address];
    }
    
    // Remove duplicate addresses from the list.
    // This is done using an array rather than a set
    // to preserve insertion order of addresses.
    for (int i = 0; i < [array count]; i++) {
        NSString *addr1 = [array objectAtIndex:i];
        
        for (int j = 1; j < [array count]; j++) {
            if (i == j) {
                continue;
            }
            
            NSString *addr2 = [array objectAtIndex:j];
            
            if ([addr1 isEqualToString:addr2]) {
                // Remove the last address
                [array removeObjectAtIndex:j];
                
                // Begin searching again from the start
                i = -1;
                break;
            }
        }
    }
    
    return array;
}

- (void) discoverHost {
    BOOL receivedResponse = NO;

    // Exfil: older builds saved the PC's Tailscale address as its home address
    // (Apollo reports whichever address it was reached on). Drop it so the real
    // home address can be learned again; the Tailscale one stays in .address.
    if ([Utils exfilIsTailscaleAddress:_host.localAddress]) {
        if (_host.address == nil) {
            _host.address = _host.localAddress;
        }
        _host.localAddress = nil;
    }

    NSArray *addresses = [self getHostAddressList];
    
    Log(LOG_D, @"%@ has %d unique addresses", _host.name, [addresses count]);
    
    // Give the PC 2 tries to respond before declaring it offline if we've seen it before.
    // If this is an unknown PC, update the status after 1 attempt to get the UI refreshed quickly.
    for (int i = 0; i < (_host.state == StateUnknown ? 1 : 2); i++) {
        for (NSString *address in addresses) {
            if (self.cancelled) {
                // Get out without updating the status because
                // it might not have finished checking the various
                // addresses
                return;
            }
            
            ServerInfoResponse* serverInfoResp = [self requestInfoAtAddress:address cert:_host.serverCert];
            receivedResponse = [self checkResponse:serverInfoResp];
            if (receivedResponse) {
                _host.activeAddress = address;
                [serverInfoResp populateHost:_host];
                
                // Update the database using the response
                DataManager *dataManager = [[DataManager alloc] init];
                [dataManager updateHost:_host];

                // Exfil: learn the PC's Tailscale address (for away from home) and
                // its home address (so home Wi-Fi skips Tailscale) from Exfil PC
                if (_host.pairState == PairStatePaired) {
                    [self exfilImportAddresses];
                }
                break;
            }
        }
        
        if (receivedResponse) {
            Log(LOG_D, @"Received serverinfo response on try %d", i);
            break;
        }
    }

    _host.state = receivedResponse ? StateOnline : StateOffline;
    if (receivedResponse) {
        Log(LOG_D, @"Received response from: %@\n{\n\t address:%@ \n\t localAddress:%@ \n\t externalAddress:%@ \n\t ipv6Address:%@ \n\t uuid:%@ \n\t mac:%@ \n\t pairState:%d \n\t online:%d \n\t activeAddress:%@ \n}", _host.name, _host.address, _host.localAddress, _host.externalAddress, _host.ipv6Address, _host.uuid, _host.mac, _host.pairState, _host.state, _host.activeAddress);
    }
}

- (ServerInfoResponse*) requestInfoAtAddress:(NSString*)address cert:(NSData*)cert {
    HttpManager* hMan = [[HttpManager alloc] initWithAddress:address httpsPort:0 serverCert:cert];
    ServerInfoResponse* response = [[ServerInfoResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:response
                                                       withUrlRequest:[hMan newServerInfoRequest:true]
                                       fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
    return response;
}

// ---------------------------------------------------------------- Exfil

// Private home-network IPv4 (10/8, 172.16/12, 192.168/16). Not Tailscale's 100.64/10.
static BOOL ExfilIsHomeIPv4(NSString* addr) {
    struct in_addr a;
    if (addr == nil || inet_pton(AF_INET, [addr UTF8String], &a) != 1) return NO;
    uint32_t ip = ntohl(a.s_addr);
    return (ip & 0xFF000000) == 0x0A000000 || (ip & 0xFFF00000) == 0xAC100000 || (ip & 0xFFFF0000) == 0xC0A80000;
}

static BOOL ExfilIsTailscale(NSString* addr) {
    if (addr == nil) return NO;
    struct in_addr a;
    if (inet_pton(AF_INET, [addr UTF8String], &a) == 1) {
        return (ntohl(a.s_addr) & 0xFFC00000) == 0x64400000; // 100.64.0.0/10
    }
    return [[addr lowercaseString] hasPrefix:@"fd7a:115c:a1e0:"];
}

// A host name's first IPv4 (else IPv6) address; an IP or unresolvable name is returned as is
static NSString* ExfilResolveName(NSString* host) {
    if (host.length == 0) return host;
    struct in_addr a4; struct in6_addr a6;
    if (inet_pton(AF_INET, host.UTF8String, &a4) == 1 || inet_pton(AF_INET6, host.UTF8String, &a6) == 1) return host;
    struct addrinfo hints = {0}, *res = NULL;
    hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(host.UTF8String, NULL, &hints, &res) != 0 || res == NULL) return host;
    NSString* found = nil;
    char buf[INET6_ADDRSTRLEN];
    for (int pass = 0; pass < 2 && found == nil; pass++) {
        for (struct addrinfo* r = res; r != NULL; r = r->ai_next) {
            if (pass == 0 && r->ai_family == AF_INET
                && inet_ntop(AF_INET, &((struct sockaddr_in*)r->ai_addr)->sin_addr, buf, sizeof(buf))) { found = @(buf); break; }
            if (pass == 1 && r->ai_family == AF_INET6
                && inet_ntop(AF_INET6, &((struct sockaddr_in6*)r->ai_addr)->sin6_addr, buf, sizeof(buf))) { found = @(buf); break; }
        }
    }
    freeaddrinfo(res);
    return found ?: host;
}

// When a paired PC answers, ask Exfil PC (TCP 47920, GET /exfil/info) for its
// addresses:
//  - Reached at home: keep its Tailscale address as the PC's address, so the
//    phone can reach it away from home without typing anything.
//  - Its home-network address ("lan_ipv4", Exfil PC 0.2.6+): keep it as the
//    PC's local address. That is tried first on every poll, so on the home
//    Wi-Fi the stream goes straight to the PC even with Tailscale on, and away
//    from home it simply doesn't answer and the Tailscale address is used.
// Runs on this worker's background thread; at most once every 10 minutes per PC.
- (void) exfilImportAddresses {
    static NSMutableDictionary<NSString*, NSDate*>* lastTry;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lastTry = [NSMutableDictionary dictionary]; });

    NSString* uuid = _host.uuid;
    NSString* active = [Utils addressPortStringToAddress:_host.activeAddress];
    // Reached by name (a Tailscale name like "mypc"): classify by the IP it resolves to
    active = ExfilResolveName(active);
    BOOL atHome = ExfilIsHomeIPv4(active);
    BOOL viaTailscale = ExfilIsTailscale(active);
    if (uuid == nil || active == nil || (!atHome && !viaTailscale)) return;
    // Nothing to learn: at home with the Tailscale address saved, or over
    // Tailscale with the home address saved
    NSString* current = _host.address ? [Utils addressPortStringToAddress:_host.address] : nil;
    BOOL haveHome = ExfilIsHomeIPv4([Utils addressPortStringToAddress:_host.localAddress]);
    if (viaTailscale && haveHome) return;
    if (atHome && haveHome && ExfilIsTailscale(current)) return;

    @synchronized (lastTry) {
        NSDate* last = lastTry[uuid];
        if (last != nil && -[last timeIntervalSinceNow] < 600) return;
        lastTry[uuid] = [NSDate date];
    }

    NSString* hostPart = [active containsString:@":"] ? [NSString stringWithFormat:@"[%@]", active] : active;
    NSURL* url = [NSURL URLWithString:[NSString stringWithFormat:@"http://%@:47920/exfil/info", hostPart]];
    NSURLSessionConfiguration* cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.timeoutIntervalForRequest = 3;
    cfg.timeoutIntervalForResource = 3;
    NSURLSession* session = [NSURLSession sessionWithConfiguration:cfg];
    __block NSDictionary* info = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[session dataTaskWithURL:url completionHandler:^(NSData* data, NSURLResponse* resp, NSError* err) {
        if (err == nil && [(NSHTTPURLResponse*)resp statusCode] == 200 && data != nil) {
            id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([obj isKindOfClass:[NSDictionary class]]) info = obj;
        }
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC));
    [session finishTasksAndInvalidate];
    if (info == nil) return; // Exfil PC isn't running (or is older than 0.2.5)

    BOOL changed = NO;
    unsigned short port = [Utils addressPortStringToPort:_host.activeAddress] ?: 47989;

    // The home address
    id lan = info[@"lan_ipv4"];
    NSArray* lanList = [lan isKindOfClass:[NSArray class]] ? lan : ([lan isKindOfClass:[NSString class]] ? @[lan] : @[]);
    NSString* home = atHome ? active : nil;
    if (home == nil) {
        for (id a in lanList) {
            if ([a isKindOfClass:[NSString class]] && ExfilIsHomeIPv4(a)) { home = a; break; }
        }
    }
    if (home != nil) {
        NSString* local = [Utils addressAndPortToAddressPortString:home port:port];
        if (![local isEqualToString:_host.localAddress]) {
            Log(LOG_I, @"Exfil: saved %@'s home address %@ (was %@)", _host.name, local, _host.localAddress);
            _host.localAddress = local;
            changed = YES;
        }
    }

    // The Tailscale address. Keep an address the user typed that isn't an IP
    // (a Tailscale machine name works away from home too).
    if (atHome && (current == nil || ExfilIsHomeIPv4(current) || ExfilIsTailscale(current))) {
        NSString* ts = nil;
        id v4 = info[@"tailscale_ipv4"], v6 = info[@"tailscale_ipv6"];
        if ([v4 isKindOfClass:[NSString class]] && ExfilIsTailscale(v4)) {
            ts = v4;
        } else if ([v6 isKindOfClass:[NSString class]] && ExfilIsTailscale(v6)) {
            ts = [Utils addressAndPortToAddressPortString:v6 port:47989];
        }
        if (ts != nil && ![ts isEqualToString:_host.address]) {
            Log(LOG_I, @"Exfil: saved %@'s Tailscale address %@ (was %@)", _host.name, ts, _host.address);
            _host.address = ts;
            changed = YES;
        }
    }

    if (changed) {
        DataManager *dataManager = [[DataManager alloc] init];
        [dataManager updateHost:_host];
    }
}

- (BOOL) checkResponse:(ServerInfoResponse*)response {
    if ([response isStatusOk]) {
        // If the response is from a different host then do not update this host
        if ((_host.uuid == nil || [[response getStringTag:TAG_UNIQUE_ID] isEqualToString:_host.uuid])) {
            return YES;
        } else {
            Log(LOG_I, @"Received response from incorrect host: %@ expected: %@", [response getStringTag:TAG_UNIQUE_ID], _host.uuid);
        }
    }
    return NO;
}

@end
