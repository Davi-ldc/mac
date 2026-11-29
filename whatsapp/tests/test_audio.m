// Streaming WAV & Ogg/Opus voice-note (PTT) decoder, seek, rate switching, waveform peak, and packet-bomb tests.
#ifndef MC_RELEASE

#import <Foundation/Foundation.h>
#include <math.h>
#include <string.h>

#import "mc_test.h"
#import "media/audio_ptt.h"
#import "mock_sync.h"

#pragma mark - 1. Audio PTT Player WAV Decode, Waveform & Dry-Run Controls

MC_TEST(Foundation_AudioPTTPlayerWAVDryRun) {
    NSURL *dir = MCTestMakeTempDir(@"audio-ptt");
    NSString *wavPath = [dir.path stringByAppendingPathComponent:@"voice_note.wav"];
    MCExpect(WATestWriteSampleWAV(wavPath, 0.5, 440.0, 16000), @"Failed to generate test WAV");

    NSArray<NSNumber *> *peaks = [WAAudioPTTPlayer extractWaveformPeaksFromFile:wavPath barCount:32];
    MCExpectEqualInt(peaks.count, 32);
    float maxPeak = 0.0f;
    for (NSNumber *n in peaks) {
        float v = n.floatValue;
        MCExpect(v >= 0.0f && v <= 1.001f, @"Waveform peak out of [0..1] range: %f", v);
        if (v > maxPeak) maxPeak = v;
    }
    MCExpect(maxPeak > 0.9f, @"Expected normalized peak near 1.0, got %f", maxPeak);

    WAAudioPTTPlayer *player = [WAAudioPTTPlayer new];
    player.dryRunMode = YES;
    __block NSUInteger stateCallbacks = 0;
    player.onStateChange = ^(NSString * _Nullable msgID, BOOL playing, double curSec, double durSec) {
        stateCallbacks++;
    };

    MCExpect([player playFileAtPath:wavPath messageID:@"ptt-1"], @"playFileAtPath failed in dry-run");
    MCExpect(player.isPlaying, @"Player should be playing");
    MCExpectEqualStr(player.playingMessageID, @"ptt-1");
    MCExpect(fabs(player.durationSec - 0.5) < 0.05, @"Unexpected duration: %f", player.durationSec);

    player.playbackRate = 1.5f;
    MCExpect(fabsf(player.playbackRate - 1.5f) < 0.01f, @"Playback rate mismatch");

    [player seekToFraction:0.5];
    MCExpect(fabs(player.currentTimeSec - 0.25) < 0.05, @"Seek position mismatch: %f", player.currentTimeSec);

    [player pause];
    MCExpect(!player.isPlaying, @"Player should be paused");
    [player resume];
    MCExpect(player.isPlaying, @"Player should have resumed");
    [player stop];
    MCExpect(!player.isPlaying && player.playingMessageID == nil, @"Player should be stopped");
    MCExpect(stateCallbacks >= 4, @"Expected state change callbacks, got %lu", (unsigned long)stateCallbacks);

    MCTestRemoveTempDir(dir);
}

#pragma mark - 2. Audio PTT Header Validation & Malformed Ogg Packet Cap

MC_TEST(Foundation_R1AudioPTTCapsAndValidation) {
    NSURL *dir = MCTestMakeTempDir(@"r1-audio-caps");
    WAAudioPTTPlayer *player = [WAAudioPTTPlayer new];
    player.dryRunMode = YES;

    MCExpect(![player playFileAtPath:@"/nonexistent/audio.wav" messageID:@"bad-1"], @"Missing file must return NO");

    NSString *junkPath = [dir.path stringByAppendingPathComponent:@"junk.bin"];
    [@"not an audio file at all" writeToFile:junkPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    MCExpect(![player playFileAtPath:junkPath messageID:@"bad-2"], @"Unsupported magic header must return NO");

    // Craft an Ogg file with >64 KiB single packet (2 pages * 200 * 255 = 102000 bytes > 64 KiB cap).
    NSMutableData *bombOgg = [NSMutableData data];
    for (int p = 0; p < 2; p++) {
        uint8_t hdr[27] = { 'O', 'g', 'g', 'S', 0, (p == 0 ? 0x02 : 0x01) };
        hdr[26] = 200;
        [bombOgg appendBytes:hdr length:27];
        uint8_t lacing[200];
        memset(lacing, 255, sizeof(lacing));
        [bombOgg appendBytes:lacing length:sizeof(lacing)];
        NSMutableData *zeros = [NSMutableData dataWithLength:200 * 255];
        [bombOgg appendData:zeros];
    }
    NSString *bombPath = [dir.path stringByAppendingPathComponent:@"bomb.ogg"];
    [bombOgg writeToFile:bombPath atomically:YES];
    MCExpect(![player playFileAtPath:bombPath messageID:@"bad-3"], @"Oversized Ogg packet (>64 KiB) must be rejected");

    // Verify valid Ogg/Opus decoding under Hardened Runtime (statically linked libopus).
    NSString *validOggPath = [dir.path stringByAppendingPathComponent:@"valid.ogg"];
    MCExpect(WATestWriteSampleOggOpus(validOggPath, 5), @"Failed to write sample Ogg/Opus");
    MCExpect([player playFileAtPath:validOggPath messageID:@"ogg-ok"], @"Valid Ogg/Opus voice note must decode under Hardened Runtime");
    MCExpect(player.durationSec >= 0.08 && player.durationSec <= 0.15, @"Expected ~0.10s Ogg/Opus duration, got %.3f", player.durationSec);
    NSArray<NSNumber *> *peaks = [WAAudioPTTPlayer extractWaveformPeaksFromFile:validOggPath barCount:16];
    MCExpectEqualInt(peaks.count, 16);
    [player stop];

    MCTestRemoveTempDir(dir);
}

#pragma mark - 3. Streaming Ogg/Opus PTT Seek, Rate Switching, Peaks & Security

MC_TEST(Foundation_AudioPTTStreamingOggOpusSeekRatePeaksAndSecurity) {
    NSURL *dir = MCTestMakeTempDir(@"audio-ogg-stream");
    NSString *oggPath = [dir.path stringByAppendingPathComponent:@"note_1s.ogg"];
    // 50 x 20ms frames = 1.000s @ 48 kHz granule clock (24,000 decoded frames @ 24 kHz).
    MCExpect(WATestWriteSampleOggOpus(oggPath, 50), @"Failed to generate 1.0s Ogg/Opus voice note");

    // 1. Streaming waveform peak extraction
    NSArray<NSNumber *> *peaks = [WAAudioPTTPlayer extractWaveformPeaksFromFile:oggPath barCount:32];
    MCExpectEqualInt(peaks.count, 32);
    for (NSNumber *n in peaks) {
        float v = n.floatValue;
        MCExpect(isfinite(v) && v >= 0.0f && v <= 1.001f, @"Ogg waveform peak out of [0..1]: %f", v);
    }

    // 2. Dry-run streaming playback, seek accuracy & rate switching (1x / 1.5x / 2x + clamping)
    WAAudioPTTPlayer *player = [WAAudioPTTPlayer new];
    player.dryRunMode = YES;
    MCExpect([player playFileAtPath:oggPath messageID:@"ogg-stream-1"], @"Failed opening 1.0s Ogg/Opus");
    MCExpect(player.isPlaying, @"Player should be playing");
    MCExpect(fabs(player.durationSec - 1.0) < 0.02, @"Expected 1.00s duration, got %.4f", player.durationSec);

    double seekPoints[5] = { 0.25, 0.50, 0.75, 0.0, 1.0 };
    for (int i = 0; i < 5; i++) {
        double frac = seekPoints[i];
        [player seekToFraction:frac];
        double expected = frac * player.durationSec;
        MCExpect(fabs(player.currentTimeSec - expected) < 0.025,
                 @"Seek accuracy failed at %.2f: expected %.3fs, got %.3fs",
                 frac, expected, player.currentTimeSec);
    }

    player.playbackRate = 1.0f;
    MCExpect(fabsf(player.playbackRate - 1.0f) < 0.001f, @"1.0x rate mismatch");
    player.playbackRate = 1.5f;
    MCExpect(fabsf(player.playbackRate - 1.5f) < 0.001f, @"1.5x rate mismatch");
    player.playbackRate = 2.0f;
    MCExpect(fabsf(player.playbackRate - 2.0f) < 0.001f, @"2.0x rate mismatch");
    player.playbackRate = 4.0f;
    MCExpect(fabsf(player.playbackRate - 2.0f) < 0.001f, @"Rate should clamp at 2.0x");
    player.playbackRate = 0.1f;
    MCExpect(fabsf(player.playbackRate - 0.5f) < 0.001f, @"Rate should clamp at 0.5x");

    [player pause];
    MCExpect(!player.isPlaying, @"Expected paused state");
    [player resume];
    MCExpect(player.isPlaying, @"Expected resumed state");
    [player stop];

    // 3. Reject bad magic
    NSString *badMagicPath = [dir.path stringByAppendingPathComponent:@"bad_magic.ogg"];
    [@"NOT_OGG_OR_RIFF_HEADER" writeToFile:badMagicPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    MCExpect(![player playFileAtPath:badMagicPath messageID:@"bad-magic"], @"Bad magic must be rejected");
    MCExpectEqualInt([WAAudioPTTPlayer extractWaveformPeaksFromFile:badMagicPath barCount:16].count, 0);

    // 4. Reject >64 KiB single Ogg packet bomb
    NSMutableData *bomb = [NSMutableData data];
    for (int p = 0; p < 2; p++) {
        uint8_t hdr[27] = { 'O', 'g', 'g', 'S', 0, (p == 0 ? 0x02 : 0x01) };
        hdr[26] = 200; // 2 * 200 * 255 = 102,000 bytes > 64 KiB
        [bomb appendBytes:hdr length:27];
        uint8_t lacing[200];
        memset(lacing, 255, sizeof(lacing));
        [bomb appendBytes:lacing length:sizeof(lacing)];
        [bomb appendData:[NSMutableData dataWithLength:200 * 255]];
    }
    NSString *bombPath = [dir.path stringByAppendingPathComponent:@"packet_bomb.ogg"];
    [bomb writeToFile:bombPath atomically:YES];
    MCExpect(![player playFileAtPath:bombPath messageID:@"bomb"], @">64 KiB Ogg packet bomb must be rejected");
    MCExpectEqualInt([WAAudioPTTPlayer extractWaveformPeaksFromFile:bombPath barCount:16].count, 0);

    MCTestRemoveTempDir(dir);
}

#pragma mark - 4. Pitch-Preserving Time-Stretch at 1.5x and 2.0x

extern BOOL WAAudioPTTMeasureTimePitchRate(double sampleRate,
                                           float rate,
                                           double freqHz,
                                           double *outMeasuredHz,
                                           double *outInputRatio);

MC_TEST(Foundation_AudioPTTTimePitchPreservesPitchAt2x) {
    double hz15 = 0.0, ratio15 = 0.0;
    MCExpect(WAAudioPTTMeasureTimePitchRate(24000.0, 1.5f, 440.0, &hz15, &ratio15),
             @"NewTimePitch render at 1.5x failed");
    MCExpect(fabs(ratio15 - 1.5) < 0.15, @"Expected ~1.5x input consumption, got %.2f", ratio15);
    MCExpect(fabs(hz15 - 440.0) < 35.0, @"Expected preserved ~440 Hz pitch at 1.5x, got %.1f Hz", hz15);

    double hz20 = 0.0, ratio20 = 0.0;
    MCExpect(WAAudioPTTMeasureTimePitchRate(24000.0, 2.0f, 440.0, &hz20, &ratio20),
             @"NewTimePitch render at 2.0x failed");
    MCExpect(fabs(ratio20 - 2.0) < 0.15, @"Expected ~2.0x input consumption, got %.2f", ratio20);
    MCExpect(fabs(hz20 - 440.0) < 35.0, @"Expected preserved ~440 Hz pitch at 2.0x, got %.1f Hz", hz20);
}

#endif
