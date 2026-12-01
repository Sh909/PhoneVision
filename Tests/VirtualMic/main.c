// Loads the PhoneVision Micrófono plug-in the way coreaudiod does and checks it without
// installing it: properties, formats, and that audio written to the output comes back on the
// input (and silence when nothing was written).   Tests/VirtualMic/run.sh
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <math.h>
#include <string.h>

static int failures = 0;
static void check(int ok, const char* what) { printf("%s %s\n", ok ? "PASS" : "FAIL", what); if (!ok) failures++; }

static OSStatus HostPropertiesChanged(AudioServerPlugInHostRef h, AudioObjectID o, UInt32 n, const AudioObjectPropertyAddress* a) { return 0; }
static OSStatus HostCopyFromStorage(AudioServerPlugInHostRef h, CFStringRef k, CFPropertyListRef* d) { *d = NULL; return 0; }
static OSStatus HostWriteToStorage(AudioServerPlugInHostRef h, CFStringRef k, CFPropertyListRef d) { return 0; }
static OSStatus HostDeleteFromStorage(AudioServerPlugInHostRef h, CFStringRef k) { return 0; }
static OSStatus HostRequestConfigChange(AudioServerPlugInHostRef h, AudioObjectID o, UInt64 a, void* i) { return 0; }

int main(int argc, char** argv) {
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8*)argv[1], strlen(argv[1]), true);
    CFPlugInRef plugin = CFPlugInCreate(NULL, url);
    check(plugin != NULL, "bundle loads as a CFPlugIn");
    CFArrayRef factories = CFPlugInFindFactoriesForPlugInType(kAudioServerPlugInTypeUUID);
    check(factories && CFArrayGetCount(factories) == 1, "one Audio Server Plug-in factory");
    IUnknownVTbl** unknown = (IUnknownVTbl**)CFPlugInInstanceCreate(NULL, (CFUUIDRef)CFArrayGetValueAtIndex(factories, 0), kAudioServerPlugInTypeUUID);
    check(unknown != NULL, "factory creates the driver");
    AudioServerPlugInDriverRef d = NULL;
    (*unknown)->QueryInterface(unknown, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), (LPVOID*)&d);
    check(d != NULL, "driver interface");
    AudioServerPlugInHostInterface host = { HostPropertiesChanged, HostCopyFromStorage, HostWriteToStorage, HostDeleteFromStorage, HostRequestConfigChange };
    check((*d)->Initialize(d, &host) == 0, "Initialize");

    AudioObjectPropertyAddress a = { kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    AudioObjectID dev = 0; UInt32 size = 0;
    (*d)->GetPropertyData(d, kAudioObjectPlugInObject, 0, &a, 0, NULL, sizeof(dev), &size, &dev);
    check(dev == 2 && size == sizeof(dev), "plug-in lists one device");

    CFStringRef s = NULL;
    a.mSelector = kAudioObjectPropertyName;
    (*d)->GetPropertyData(d, dev, 0, &a, 0, NULL, sizeof(s), &size, &s);
    char name[128] = ""; if (s) { CFStringGetCString(s, name, sizeof(name), kCFStringEncodingUTF8); CFRelease(s); }
    printf("     device name: %s\n", name);
    check(strcmp(name, "PhoneVision Micrófono") == 0, "device name");
    a.mSelector = kAudioDevicePropertyDeviceUID;
    (*d)->GetPropertyData(d, dev, 0, &a, 0, NULL, sizeof(s), &size, &s);
    char uid[128] = ""; if (s) { CFStringGetCString(s, uid, sizeof(uid), kCFStringEncodingUTF8); }
    check(strcmp(uid, "PhoneVisionMic_UID") == 0, "device UID");
    AudioObjectID found = 0;
    a.mSelector = kAudioPlugInPropertyTranslateUIDToDevice;
    (*d)->GetPropertyData(d, kAudioObjectPlugInObject, 0, &a, sizeof(s), &s, sizeof(found), &size, &found);
    check(found == dev, "UID translates to the device");
    if (s) CFRelease(s);

    AudioObjectID streams[2] = {0, 0};
    a.mSelector = kAudioDevicePropertyStreams; a.mScope = kAudioObjectPropertyScopeInput;
    (*d)->GetPropertyData(d, dev, 0, &a, 0, NULL, sizeof(streams), &size, streams);
    check(size == sizeof(AudioObjectID) && streams[0] == 3, "one input stream");
    a.mScope = kAudioObjectPropertyScopeOutput;
    (*d)->GetPropertyData(d, dev, 0, &a, 0, NULL, sizeof(streams), &size, streams);
    check(size == sizeof(AudioObjectID) && streams[0] == 4, "one output stream");

    UInt32 v = 9;
    a.mSelector = kAudioDevicePropertyDeviceCanBeDefaultDevice; a.mScope = kAudioObjectPropertyScopeInput;
    (*d)->GetPropertyData(d, dev, 0, &a, 0, NULL, sizeof(v), &size, &v);
    check(v == 1, "can be the default input");
    a.mScope = kAudioObjectPropertyScopeOutput;
    (*d)->GetPropertyData(d, dev, 0, &a, 0, NULL, sizeof(v), &size, &v);
    check(v == 0, "never the default output");

    AudioStreamBasicDescription f; memset(&f, 0, sizeof(f));
    a.mSelector = kAudioStreamPropertyVirtualFormat; a.mScope = kAudioObjectPropertyScopeGlobal;
    (*d)->GetPropertyData(d, 3, 0, &a, 0, NULL, sizeof(f), &size, &f);
    printf("     format: %.0f Hz, %u ch, %u bits float\n", f.mSampleRate, f.mChannelsPerFrame, f.mBitsPerChannel);
    check(f.mSampleRate == 48000 && f.mChannelsPerFrame == 2 && (f.mFormatFlags & kAudioFormatFlagIsFloat), "48 kHz stereo float");

    // IO: write a tone at sample times 1000…1511, read it back.
    check((*d)->StartIO(d, dev, 1) == 0, "StartIO");
    Float64 st = 0; UInt64 ht = 0, seed = 0;
    check((*d)->GetZeroTimeStamp(d, dev, 1, &st, &ht, &seed) == 0 && ht > 0, "zero time stamp");
    enum { N = 512 };
    float out[N * 2], in[N * 2];
    for (int i = 0; i < N; i++) { out[2 * i] = out[2 * i + 1] = 0.5f * sinf(2 * M_PI * 440 * i / 48000.0f); }
    AudioServerPlugInIOCycleInfo cyc; memset(&cyc, 0, sizeof(cyc));
    cyc.mOutputTime.mSampleTime = 1000;
    (*d)->DoIOOperation(d, dev, 4, 1, kAudioServerPlugInIOOperationWriteMix, N, &cyc, out, NULL);
    memset(in, 0xFF, sizeof(in));
    cyc.mInputTime.mSampleTime = 1000;
    (*d)->DoIOOperation(d, dev, 3, 2, kAudioServerPlugInIOOperationReadInput, N, &cyc, in, NULL);
    check(memcmp(in, out, sizeof(out)) == 0, "input returns what was written to the output");
    // A second app reading the same moment gets it too.
    memset(in, 0, sizeof(in));
    (*d)->DoIOOperation(d, dev, 3, 3, kAudioServerPlugInIOOperationReadInput, N, &cyc, in, NULL);
    check(memcmp(in, out, sizeof(out)) == 0, "a second reader gets the same audio");
    // Half written, half not: the unwritten half is silent.
    cyc.mInputTime.mSampleTime = 1000 + N / 2;
    (*d)->DoIOOperation(d, dev, 3, 2, kAudioServerPlugInIOOperationReadInput, N, &cyc, in, NULL);
    int silentTail = 1; for (int i = N; i < 2 * N; i++) if (in[i] != 0) silentTail = 0;
    check(memcmp(in, &out[N], N * sizeof(float)) == 0 && silentTail, "frames never written read as silence");
    // A ring lap later the old audio must not come back.
    cyc.mInputTime.mSampleTime = 1000 + 65536;
    (*d)->DoIOOperation(d, dev, 3, 2, kAudioServerPlugInIOOperationReadInput, N, &cyc, in, NULL);
    int silent = 1; for (int i = 0; i < 2 * N; i++) if (in[i] != 0) silent = 0;
    check(silent, "old audio does not repeat a ring later");
    check((*d)->StopIO(d, dev, 1) == 0, "StopIO");

    printf(failures == 0 ? "ALL PASSED\n" : "%d FAILURES\n", failures);
    return failures == 0 ? 0 : 1;
}
