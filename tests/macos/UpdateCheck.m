// Disposable offline bundles. No login keychain or production signing identity.
#import "Transfer.h"
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>
#define expect(...)                                                                                        \
  do {                                                                                                     \
    if (!(__VA_ARGS__)) {                                                                                  \
      fprintf(stderr, "FAIL update-check at %d\n", __LINE__);                                              \
      exit(1);                                                                                             \
    }                                                                                                      \
  } while (0)

static SecKeyRef ephemeral(void) {
  NSDictionary *opts = @{
    (__bridge id)kSecAttrKeyType : (__bridge id)kSecAttrKeyTypeECSECPrimeRandom,
    (__bridge id)kSecAttrKeySizeInBits : @256,
    (__bridge id)kSecAttrIsPermanent : @NO
  };
  SecKeyRef key = SecKeyCreateRandomKey((__bridge CFDictionaryRef)opts, NULL);
  expect(key);
  return key;
}
static NSData *publicKey(SecKeyRef key) {
  SecKeyRef pub = SecKeyCopyPublicKey(key);
  expect(pub);
  NSData *bytes = CFBridgingRelease(SecKeyCopyExternalRepresentation(pub, NULL));
  CFRelease(pub);
  expect(bytes.length == 65);
  return bytes;
}
static void run(NSString *tool, NSArray *args) {
  NSTask *t = [NSTask new];
  t.executableURL = [NSURL fileURLWithPath:tool];
  t.arguments = args;
  expect([t launchAndReturnError:NULL]);
  [t waitUntilExit];
  expect(!t.terminationStatus);
}
static NSData *encode(id value) {
  return [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingSortedKeys error:NULL];
}
static NSData *signPayload(NSData *data, SecKeyRef key) {
  NSData *sig = CFBridgingRelease(SecKeyCreateSignature(
      key, kSecKeyAlgorithmECDSASignatureMessageX962SHA256, (__bridge CFDataRef)data, NULL));
  expect(sig);
  return sig;
}
static QAOffer *verify(NSData *data, NSData *signature, NSData *pub) {
  NSData *feed = encode(@{
    @"payload" : [data base64EncodedStringWithOptions:0],
    @"signature" : [signature base64EncodedStringWithOptions:0]
  });
  return qa_release_verify(feed.bytes, feed.length, pub.bytes, pub.length);
}
int main(int argc, char **argv) {
  @autoreleasepool {
    expect(argc == 2);
    NSString *base = [@(argv[1]) stringByResolvingSymlinksInPath];
    expect([base.lastPathComponent hasPrefix:@"update-check."]);
    NSString *installed = [base stringByAppendingPathComponent:@"QuickAttach.app"];
    expect([NSBundle.mainBundle.bundleURL.path.stringByResolvingSymlinksInPath isEqual:installed]);
    NSString *candidate = [base stringByAppendingPathComponent:@"new/QuickAttach.app"],
             *zip = [base stringByAppendingPathComponent:@"fixture.zip"];
    SecKeyRef first = ephemeral(), other = ephemeral();
    NSData *pub = publicKey(first), *alternate = publicKey(other);
    NSString *info = [candidate stringByAppendingPathComponent:@"Contents/Info.plist"];
    NSMutableDictionary *values = [NSMutableDictionary dictionaryWithContentsOfFile:info];
    NSString *pin = [@"" stringByPaddingToLength:64 withString:@"0" startingAtIndex:0];
    values[@"QACodeSigningCertificateSHA256"] = pin;
    values[@"QAUpdatePublicKey"] = [pub base64EncodedStringWithOptions:0];
    expect([values writeToFile:info atomically:YES]);
    run(@"/usr/bin/codesign", @[ @"--force", @"-s", @"-", @"--options", @"runtime", candidate ]);
    run(@"/usr/bin/ditto", @[ @"-c", @"-k", @"--keepParent", candidate, zip ]);
    NSData *bytes = [NSData dataWithContentsOfFile:zip];
    uint8_t hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, hash);
    NSMutableDictionary *fields = [@{
      @"bundle" : @"app.quickattach.updatecheck",
      @"version" : @"0.10.0",
      @"build" : @10,
      @"minimumOS" : @"14.0",
      @"size" : @(bytes.length),
      @"sha256" : [[NSData dataWithBytes:hash length:sizeof(hash)] base64EncodedStringWithOptions:0]
    } mutableCopy];
    NSData *legacy = encode(fields);
    QAOffer *oldFeed = verify(legacy, signPayload(legacy, first), pub);
    expect(oldFeed && !qa_release_info(oldFeed).english);
    qa_release_drop(oldFeed);
    fields[@"highlights"] = @{@"en" : @"Find files faster.", @"zh-Hans" : @"更快找到文件。"};
    NSData *data = encode(fields), *sig = signPayload(data, first);
    QAOffer *offer = verify(data, sig, pub);
    expect(offer);
    QAOfferDetail detail = qa_release_info(offer);
    expect([@(detail.english) isEqual:@"Find files faster."] &&
           [@(detail.chinese) isEqual:@"更快找到文件。"]);
    fields[@"highlights"] = @{@"en" : @"Changed", @"zh-Hans" : @"更快找到文件。"};
    expect(!verify(encode(fields), sig, pub) && !verify(data, sig, alternate));
    NSMutableData *edited = data.mutableCopy;
    [edited appendBytes:" " length:1];
    expect(!verify(edited, sig, pub));
    expect(qa_release_newer(offer, "0.9.9", 9, 14, 0, 0) == 1 &&
           qa_release_newer(offer, "0.10.0", 10, 14, 0, 0) == 0);
    expect(qa_release_newer(offer, "1.0.0", 8, 14, 0, 0) == 0 &&
           qa_release_newer(offer, "0.9.0", 11, 14, 0, 0) == 0);
    expect([Transfer allowed:[NSURL URLWithString:@(detail.url)]]);
    for (NSString *s in @[
           @"https://github.com.evil.example/x", @"http://github.com/x", @"https://user@github.com/x",
           @"https://github.com:444/x"
         ])
      expect(![Transfer allowed:[NSURL URLWithString:s]]);
    puts("PASS bilingual highlights, legacy feed, tampering, host and version");
    QAInstalled old;
    expect(qa_installed(installed.UTF8String, true, &old));
    QAInstallation * (^stage)(QAOffer *, NSString *) = ^QAInstallation *(QAOffer *r, NSString *cert) {
      QAInstallation *txn = NULL;
      int status = qa_install_prepare(r, installed.UTF8String, old, cert.UTF8String, zip.UTF8String, &txn);
      expect((status == 0) == (txn != NULL));
      return txn;
    };
    NSMutableData *corrupt = bytes.mutableCopy;
    [corrupt appendBytes:"x" length:1];
    expect([corrupt writeToFile:zip atomically:YES] && !stage(offer, nil));
    corrupt = bytes.mutableCopy;
    ((uint8_t *)corrupt.mutableBytes)[0] ^= 1;
    expect([corrupt writeToFile:zip atomically:YES] && !stage(offer, nil));
    expect([bytes writeToFile:zip atomically:YES] && !stage(offer, pin));
    QAOffer *otherFeed = verify(data, signPayload(data, other), alternate);
    expect(otherFeed && !stage(otherFeed, nil));
    qa_release_drop(otherFeed);
    CFRelease(first);
    CFRelease(other);
    puts("PASS archive, certificate and embedded public key validation");
    QAInstallation *txn = stage(offer, nil);
    expect(txn && qa_install_swap(txn));
    QAInstalled current;
    expect(qa_installed(installed.UTF8String, false, &current) && current.inode != old.inode);
    expect(qa_install_rollback(txn) && qa_installed(installed.UTF8String, false, &current) &&
           current.inode == old.inode);
    qa_install_drop(txn);
    NSString *marker = [installed stringByAppendingPathComponent:@"Contents/Resources/old"];
    NSFileManager *fm = NSFileManager.defaultManager;
    expect([fm fileExistsAtPath:marker]);
    puts("PASS atomic replacement and rollback");
    [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
    txn = stage(offer, nil);
    qa_release_drop(offer);
    expect(txn && qa_install_swap(txn));
    relaunch([NSURL fileURLWithPath:installed], txn, NO, ^(BOOL ok) {
      expect(ok && [fm fileExistsAtPath:[base stringByAppendingPathComponent:@"restarted"]] &&
             ![fm fileExistsAtPath:marker]);
      for (NSString *s in [fm contentsOfDirectoryAtPath:base error:NULL])
        expect(![s hasPrefix:@".QuickAttach-"]);
      puts("PASS disposable agent launched updated executable and previous bundle retired");
      exit(0);
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      exit(3);
    });
    [NSRunLoop.mainRunLoop run];
    return 1;
  }
}
