#import "Verifier.h"
#import "../Fixture.h"

using namespace bssl::spake2plus;
using namespace fixture;

NSString *M0RunVerifier(NSString *step, NSString *runID, NSURL *directory) {
    NSString *deviceID = NSUUID.UUID.UUIDString;
    bool responding = [step isEqual:@"respond"];
    try {
        require(responding || [step isEqual:@"verify"], "Unknown verifier step.");
        require(isID(runID), "Invalid launch run ID.");
        NSDictionary *offer = read(directory, @"offer", runID);
        auto peerShare = bytes(offer[@"proverShare"], kShareSize);
        // Public registration record and verifier scalar from RFC 9383, Appendix C.
        auto record = bytes(@"04eb7c9db3d9a9eb1f8adab81b5794c1f13ae3e225efbe91ea487425854c7fc00f00bfedcbd09b2400142d40a14f2064ef31dfaa903b91d1faea7093d835966efd", kRegistrationRecordSize);
        auto y = bytes(@"717a72348a182085109c8d3917d6c43d59b224dc6a7fc4f0483232fa6516d8b3", kVerifierSize);
        Verifier verifier;
        require(verifier.Init(bssl::StringAsBytes(context), bssl::StringAsBytes("client"), bssl::StringAsBytes("server"),
                              bytes(w0, kVerifierSize), record, y), "Could not initialize the verifier.");
        uint8_t share[kShareSize], confirmation[kConfirmSize], key[kSecretSize];
        require(verifier.ProcessProverShare(share, confirmation, key, peerShare), "Verifier rejected the prover share.");
        require([hex(peerShare) isEqual:shareP] && [hex(share) isEqual:shareV] && [hex(confirmation) isEqual:confirmV] &&
                [hex(key) isEqual:sharedKey], "Verifier RFC vector mismatch.");
        if (responding) {
            write(directory, @{@"kind": @"reply", @"runID": runID, @"deviceID": deviceID, @"verifierShare": hex(share),
                               @"verifierConfirmation": hex(confirmation), @"sharedKeyMatchedRFC": @YES});
            return @"iPad generated the RFC share and verifier confirmation.";
        }

        // Rebuild the same verifier state across launches using the fixed RFC scalar.
        NSDictionary *reply = read(directory, @"reply", runID);
        deviceID = reply[@"deviceID"];
        require([reply[@"verifierShare"] isEqual:hex(share)] && [reply[@"verifierConfirmation"] isEqual:hex(confirmation)],
                "Stored verifier response differs.");
        NSDictionary *finish = read(directory, @"confirmation", runID);
        require([finish[@"deviceID"] isEqual:deviceID], "Device receipt ID mismatch.");
        auto peerConfirmation = bytes(finish[@"proverConfirmation"], kConfirmSize);
        require(verifier.VerifyProverConfirmation(peerConfirmation), "Verifier rejected the prover confirmation.");
        require([hex(peerConfirmation) isEqual:confirmP], "Prover confirmation differs from the RFC vector.");
        write(directory, @{@"kind": @"result", @"runID": runID, @"deviceID": deviceID, @"status": @"passed",
                           @"proverConfirmed": @YES, @"sharedKeyMatchedRFC": @YES, @"checkedAt": timestamp()});
        return @"iPad verified the Mac confirmation and RFC shared key.";
    } catch (const std::exception &e) {
        NSString *message = [NSString stringWithUTF8String:e.what()];
        if (isID(runID)) {
            try {
                write(directory, @{@"kind": responding ? @"reply" : @"result", @"runID": runID, @"deviceID": deviceID,
                                   @"status": @"failed", @"reason": message, @"checkedAt": timestamp()});
            } catch (const std::exception &) {
                return [@"Failed to save the result. " stringByAppendingString:message];
            }
        }
        return [@"Failed. " stringByAppendingString:message];
    }
}
