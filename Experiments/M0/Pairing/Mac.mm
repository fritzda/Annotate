#import "Fixture.h"

#include <cstdio>

using namespace bssl::spake2plus;
using namespace fixture;

static NSString *offerFrom(Prover &prover) {
    // Public prover inputs from RFC 9383, Appendix C.
    auto w1 = bytes(@"7e945f34d78785b8a3ef44d0df5a1a97d6b3b460409a345ca7830387a74b1dba", kVerifierSize);
    auto x = bytes(@"d1232c8e8693d02368976c174e2088851b8365d0d79a9eee709c6a05a2fad539", kVerifierSize);
    require(prover.Init(bssl::StringAsBytes(context), bssl::StringAsBytes("client"), bssl::StringAsBytes("server"),
                        bytes(w0, kVerifierSize), w1, x), "Could not initialize the prover.");
    uint8_t share[kShareSize];
    require(prover.GenerateShare(share), "Could not generate the prover share.");
    NSString *generated = hex(share);
    require([generated isEqual:shareP], "Prover share differs from the RFC vector.");
    return generated;
}

static void start(NSURL *directory) {
    require(![NSFileManager.defaultManager fileExistsAtPath:file(directory, @"offer").path], "Use a fresh run directory.");
    Prover prover;
    NSString *runID = NSUUID.UUID.UUIDString;
    write(directory, @{@"kind": @"offer", @"runID": runID, @"proverShare": offerFrom(prover)});
    puts(runID.UTF8String);
}

static void confirm(NSURL *directory) {
    NSDictionary *offer = read(directory, @"offer");
    NSDictionary *reply = read(directory, @"reply", offer[@"runID"]);
    Prover prover;
    require([offerFrom(prover) isEqual:offer[@"proverShare"]], "Saved offer differs from the prover share.");
    auto peerShare = bytes(reply[@"verifierShare"], kShareSize);
    auto peerConfirmation = bytes(reply[@"verifierConfirmation"], kConfirmSize);
    uint8_t confirmation[kConfirmSize], key[kSecretSize];
    require(prover.ComputeConfirmation(confirmation, key, peerShare, peerConfirmation),
            "Prover rejected the verifier's share or confirmation.");
    require([hex(peerShare) isEqual:shareV] && [hex(peerConfirmation) isEqual:confirmV] &&
            [hex(confirmation) isEqual:confirmP] && [hex(key) isEqual:sharedKey], "Prover RFC vector mismatch.");
    write(directory, @{@"kind": @"confirmation", @"runID": offer[@"runID"], @"deviceID": reply[@"deviceID"],
                       @"proverConfirmation": hex(confirmation), @"verifierConfirmed": @YES,
                       @"sharedKeyMatchedRFC": @YES, @"checkedAt": timestamp()});
    puts("Mac prover verified the iPad confirmation and RFC shared key.");
}

static void check(NSURL *directory) {
    NSDictionary *offer = read(directory, @"offer");
    NSDictionary *reply = read(directory, @"reply", offer[@"runID"]);
    NSDictionary *confirmation = read(directory, @"confirmation", offer[@"runID"]);
    NSDictionary *result = read(directory, @"result", offer[@"runID"]);
    require([reply[@"deviceID"] isEqual:confirmation[@"deviceID"]] && [reply[@"deviceID"] isEqual:result[@"deviceID"]],
            "Device receipt ID mismatch.");
    require([offer[@"proverShare"] isEqual:shareP] && [reply[@"verifierShare"] isEqual:shareV] &&
            [reply[@"verifierConfirmation"] isEqual:confirmV] && [confirmation[@"proverConfirmation"] isEqual:confirmP] &&
            [confirmation[@"verifierConfirmed"] isEqual:@YES] && [confirmation[@"sharedKeyMatchedRFC"] isEqual:@YES] &&
            [result[@"proverConfirmed"] isEqual:@YES] && [result[@"sharedKeyMatchedRFC"] isEqual:@YES] &&
            [result[@"status"] isEqual:@"passed"], "Incomplete RFC vector evidence.");
    printf("PASS · RFC 9383 Appendix C · both confirmations and shared keys matched · run %s · iPad receipt %s\n",
           [offer[@"runID"] UTF8String], [result[@"deviceID"] UTF8String]);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            require(argc == 3, "Usage: PairingHost start|confirm|check EXISTING_RUN_DIRECTORY");
            NSString *action = @(argv[1]);
            NSURL *dir = [NSURL fileURLWithPath:@(argv[2]) isDirectory:YES];
            if ([action isEqual:@"start"]) start(dir);
            else if ([action isEqual:@"confirm"]) confirm(dir);
            else if ([action isEqual:@"check"]) check(dir);
            else throw std::runtime_error("Unknown action.");
            return 0;
        } catch (const std::exception &e) {
            fprintf(stderr, "%s\n", e.what());
            return 1;
        }
    }
}
