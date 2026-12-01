// PhoneVision Micrófono — a loopback Core Audio device (Audio Server Plug-in).
//
// PhoneVision plays its audio mix into the device's output; other apps (Zoom, FaceTime, Meet…)
// pick the device as their microphone and read the same audio from its input. 48 kHz, stereo,
// float. Every frame in the ring remembers the sample time it was written for, so a reader gets
// silence (not old audio) when nothing was written for that moment, and any number of apps can
// read at once.
//
// Installed in /Library/Audio/Plug-Ins/HAL (needs an administrator); coreaudiod loads it.

#include <CoreAudio/AudioServerPlugIn.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>
#include <math.h>

#pragma mark Constants

enum {
    kObjectID_PlugIn = kAudioObjectPlugInObject,   // 1
    kObjectID_Device = 2,
    kObjectID_Stream_Input = 3,
    kObjectID_Stream_Output = 4,
};

#define kDeviceName         "PhoneVision Micrófono"
#define kManufacturer       "PhoneVision"
#define kDeviceUID          "PhoneVisionMic_UID"
#define kDeviceModelUID     "PhoneVisionMic_ModelUID"
#define kSampleRate         48000.0
#define kChannels           2
#define kBytesPerFrame      (sizeof(Float32) * kChannels)
#define kRingFrames         65536            // ~1.4 s
#define kZeroPeriod         16384            // frames between zero time stamps
#define kSafetyOffset       0
#define kLatency            0

#pragma mark State

static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;
static AudioServerPlugInHostRef gHost = NULL;
static UInt32 gRefCount = 0;
static UInt64 gIOCount = 0;
static Float64 gHostTicksPerFrame = 0;
static UInt64 gAnchorHostTime = 0;
static UInt64 gNumberTimeStamps = 0;
static bool gInputActive = true;
static bool gOutputActive = true;

static Float32 gRing[kRingFrames * kChannels];
static Float64 gStamp[kRingFrames];   // sample time each ring frame was written for (-1 = never)

#pragma mark Interface declarations

static HRESULT  PV_QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface);
static ULONG    PV_AddRef(void* inDriver);
static ULONG    PV_Release(void* inDriver);
static OSStatus PV_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost);
static OSStatus PV_CreateDevice(AudioServerPlugInDriverRef, CFDictionaryRef, const AudioServerPlugInClientInfo*, AudioObjectID*);
static OSStatus PV_DestroyDevice(AudioServerPlugInDriverRef, AudioObjectID);
static OSStatus PV_AddDeviceClient(AudioServerPlugInDriverRef, AudioObjectID, const AudioServerPlugInClientInfo*);
static OSStatus PV_RemoveDeviceClient(AudioServerPlugInDriverRef, AudioObjectID, const AudioServerPlugInClientInfo*);
static OSStatus PV_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef, AudioObjectID, UInt64, void*);
static OSStatus PV_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef, AudioObjectID, UInt64, void*);
static Boolean  PV_HasProperty(AudioServerPlugInDriverRef, AudioObjectID, pid_t, const AudioObjectPropertyAddress*);
static OSStatus PV_IsPropertySettable(AudioServerPlugInDriverRef, AudioObjectID, pid_t, const AudioObjectPropertyAddress*, Boolean*);
static OSStatus PV_GetPropertyDataSize(AudioServerPlugInDriverRef, AudioObjectID, pid_t, const AudioObjectPropertyAddress*, UInt32, const void*, UInt32*);
static OSStatus PV_GetPropertyData(AudioServerPlugInDriverRef, AudioObjectID, pid_t, const AudioObjectPropertyAddress*, UInt32, const void*, UInt32, UInt32*, void*);
static OSStatus PV_SetPropertyData(AudioServerPlugInDriverRef, AudioObjectID, pid_t, const AudioObjectPropertyAddress*, UInt32, const void*, UInt32, const void*);
static OSStatus PV_StartIO(AudioServerPlugInDriverRef, AudioObjectID, UInt32);
static OSStatus PV_StopIO(AudioServerPlugInDriverRef, AudioObjectID, UInt32);
static OSStatus PV_GetZeroTimeStamp(AudioServerPlugInDriverRef, AudioObjectID, UInt32, Float64*, UInt64*, UInt64*);
static OSStatus PV_WillDoIOOperation(AudioServerPlugInDriverRef, AudioObjectID, UInt32, UInt32, Boolean*, Boolean*);
static OSStatus PV_BeginIOOperation(AudioServerPlugInDriverRef, AudioObjectID, UInt32, UInt32, UInt32, const AudioServerPlugInIOCycleInfo*);
static OSStatus PV_DoIOOperation(AudioServerPlugInDriverRef, AudioObjectID, AudioObjectID, UInt32, UInt32, UInt32, const AudioServerPlugInIOCycleInfo*, void*, void*);
static OSStatus PV_EndIOOperation(AudioServerPlugInDriverRef, AudioObjectID, UInt32, UInt32, UInt32, const AudioServerPlugInIOCycleInfo*);

static AudioServerPlugInDriverInterface gInterface = {
    NULL,
    PV_QueryInterface, PV_AddRef, PV_Release,
    PV_Initialize, PV_CreateDevice, PV_DestroyDevice,
    PV_AddDeviceClient, PV_RemoveDeviceClient,
    PV_PerformDeviceConfigurationChange, PV_AbortDeviceConfigurationChange,
    PV_HasProperty, PV_IsPropertySettable, PV_GetPropertyDataSize, PV_GetPropertyData, PV_SetPropertyData,
    PV_StartIO, PV_StopIO, PV_GetZeroTimeStamp,
    PV_WillDoIOOperation, PV_BeginIOOperation, PV_DoIOOperation, PV_EndIOOperation
};
static AudioServerPlugInDriverInterface* gInterfacePtr = &gInterface;
static AudioServerPlugInDriverRef gDriverRef = &gInterfacePtr;

#pragma mark Factory

void* PhoneVisionMic_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID);
void* PhoneVisionMic_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID) {
    (void)inAllocator;
    if (CFEqual(inRequestedTypeUUID, kAudioServerPlugInTypeUUID)) return gDriverRef;
    return NULL;
}

#pragma mark IUnknown

static HRESULT PV_QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface) {
    if (inDriver != gDriverRef || outInterface == NULL) return kAudioHardwareBadObjectError;
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    HRESULT result = E_NOINTERFACE;
    if (CFEqual(requested, IUnknownUUID) || CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID)) {
        pthread_mutex_lock(&gLock);
        gRefCount++;
        pthread_mutex_unlock(&gLock);
        *outInterface = gDriverRef;
        result = S_OK;
    }
    CFRelease(requested);
    return result;
}

static ULONG PV_AddRef(void* inDriver) {
    if (inDriver != gDriverRef) return 0;
    pthread_mutex_lock(&gLock);
    ULONG r = ++gRefCount;
    pthread_mutex_unlock(&gLock);
    return r;
}

static ULONG PV_Release(void* inDriver) {
    if (inDriver != gDriverRef) return 0;
    pthread_mutex_lock(&gLock);
    if (gRefCount > 0) gRefCount--;
    ULONG r = gRefCount;
    pthread_mutex_unlock(&gLock);
    return r;
}

#pragma mark Basic operations

static OSStatus PV_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost) {
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    gHost = inHost;
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    Float64 hostClockFrequency = (Float64)tb.denom / (Float64)tb.numer * 1000000000.0;
    gHostTicksPerFrame = hostClockFrequency / kSampleRate;
    for (UInt32 i = 0; i < kRingFrames; i++) gStamp[i] = -1;
    return kAudioHardwareNoError;
}

static OSStatus PV_CreateDevice(AudioServerPlugInDriverRef d, CFDictionaryRef desc, const AudioServerPlugInClientInfo* c, AudioObjectID* out) {
    (void)d; (void)desc; (void)c; (void)out;
    return kAudioHardwareUnsupportedOperationError;
}
static OSStatus PV_DestroyDevice(AudioServerPlugInDriverRef d, AudioObjectID id) { (void)d; (void)id; return kAudioHardwareUnsupportedOperationError; }
static OSStatus PV_AddDeviceClient(AudioServerPlugInDriverRef d, AudioObjectID id, const AudioServerPlugInClientInfo* c) { (void)d; (void)id; (void)c; return kAudioHardwareNoError; }
static OSStatus PV_RemoveDeviceClient(AudioServerPlugInDriverRef d, AudioObjectID id, const AudioServerPlugInClientInfo* c) { (void)d; (void)id; (void)c; return kAudioHardwareNoError; }
static OSStatus PV_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef d, AudioObjectID id, UInt64 a, void* i) { (void)d; (void)id; (void)a; (void)i; return kAudioHardwareNoError; }
static OSStatus PV_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef d, AudioObjectID id, UInt64 a, void* i) { (void)d; (void)id; (void)a; (void)i; return kAudioHardwareNoError; }

#pragma mark Property helpers

static AudioStreamBasicDescription StreamFormat(void) {
    AudioStreamBasicDescription f;
    memset(&f, 0, sizeof(f));
    f.mSampleRate = kSampleRate;
    f.mFormatID = kAudioFormatLinearPCM;
    f.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
    f.mBytesPerPacket = kBytesPerFrame;
    f.mFramesPerPacket = 1;
    f.mBytesPerFrame = kBytesPerFrame;
    f.mChannelsPerFrame = kChannels;
    f.mBitsPerChannel = 32;
    return f;
}

static bool IsStream(AudioObjectID id) { return id == kObjectID_Stream_Input || id == kObjectID_Stream_Output; }

#define WRITE(type, value) do { \
    if (inDataSize < sizeof(type)) return kAudioHardwareBadPropertySizeError; \
    *((type*)outData) = (value); *outDataSize = sizeof(type); return kAudioHardwareNoError; } while (0)
#define WRITE_CFSTRING(cstr) do { \
    if (inDataSize < sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError; \
    *((CFStringRef*)outData) = CFStringCreateWithCString(NULL, (cstr), kCFStringEncodingUTF8); \
    *outDataSize = sizeof(CFStringRef); return kAudioHardwareNoError; } while (0)

#pragma mark HasProperty / IsPropertySettable / size

static Boolean PV_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t pid, const AudioObjectPropertyAddress* a) {
    (void)pid;
    if (inDriver != gDriverRef || a == NULL) return false;
    switch (inObjectID) {
    case kObjectID_PlugIn:
        switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: case kAudioObjectPropertyClass: case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyManufacturer: case kAudioObjectPropertyOwnedObjects:
        case kAudioPlugInPropertyDeviceList: case kAudioPlugInPropertyTranslateUIDToDevice:
        case kAudioPlugInPropertyResourceBundle:
            return true;
        }
        return false;
    case kObjectID_Device:
        switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: case kAudioObjectPropertyClass: case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyName: case kAudioObjectPropertyManufacturer: case kAudioObjectPropertyOwnedObjects:
        case kAudioDevicePropertyDeviceUID: case kAudioDevicePropertyModelUID: case kAudioDevicePropertyTransportType:
        case kAudioDevicePropertyRelatedDevices: case kAudioDevicePropertyClockDomain: case kAudioDevicePropertyDeviceIsAlive:
        case kAudioDevicePropertyDeviceIsRunning: case kAudioDevicePropertyDeviceCanBeDefaultDevice:
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: case kAudioDevicePropertyLatency:
        case kAudioDevicePropertyStreams: case kAudioObjectPropertyControlList: case kAudioDevicePropertySafetyOffset:
        case kAudioDevicePropertyNominalSampleRate: case kAudioDevicePropertyAvailableNominalSampleRates:
        case kAudioDevicePropertyIsHidden: case kAudioDevicePropertyZeroTimeStampPeriod:
        case kAudioDevicePropertyPreferredChannelsForStereo:
            return true;
        }
        return false;
    case kObjectID_Stream_Input:
    case kObjectID_Stream_Output:
        switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: case kAudioObjectPropertyClass: case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyOwnedObjects: case kAudioStreamPropertyIsActive: case kAudioStreamPropertyDirection:
        case kAudioStreamPropertyTerminalType: case kAudioStreamPropertyStartingChannel: case kAudioStreamPropertyLatency:
        case kAudioStreamPropertyVirtualFormat: case kAudioStreamPropertyPhysicalFormat:
        case kAudioStreamPropertyAvailableVirtualFormats: case kAudioStreamPropertyAvailablePhysicalFormats:
            return true;
        }
        return false;
    }
    return false;
}

static OSStatus PV_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t pid, const AudioObjectPropertyAddress* a, Boolean* outIsSettable) {
    if (!PV_HasProperty(inDriver, inObjectID, pid, a) || outIsSettable == NULL) return kAudioHardwareUnknownPropertyError;
    // Only the stream's active state and (fixed) formats / the (fixed) rate are "settable".
    *outIsSettable = (IsStream(inObjectID) && (a->mSelector == kAudioStreamPropertyIsActive ||
                                                a->mSelector == kAudioStreamPropertyVirtualFormat ||
                                                a->mSelector == kAudioStreamPropertyPhysicalFormat))
                  || (inObjectID == kObjectID_Device && a->mSelector == kAudioDevicePropertyNominalSampleRate);
    return kAudioHardwareNoError;
}

static UInt32 StreamCountFor(AudioObjectPropertyScope scope) {
    if (scope == kAudioObjectPropertyScopeInput || scope == kAudioObjectPropertyScopeOutput) return 1;
    return 2;
}

static OSStatus PV_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t pid, const AudioObjectPropertyAddress* a,
                                       UInt32 qSize, const void* qData, UInt32* outDataSize) {
    (void)qSize; (void)qData;
    if (!PV_HasProperty(inDriver, inObjectID, pid, a) || outDataSize == NULL) return kAudioHardwareUnknownPropertyError;
    switch (a->mSelector) {
    case kAudioObjectPropertyBaseClass: case kAudioObjectPropertyClass: *outDataSize = sizeof(AudioClassID); return 0;
    case kAudioObjectPropertyOwner: *outDataSize = sizeof(AudioObjectID); return 0;
    case kAudioObjectPropertyName: case kAudioObjectPropertyManufacturer: case kAudioPlugInPropertyResourceBundle:
    case kAudioDevicePropertyDeviceUID: case kAudioDevicePropertyModelUID:
        *outDataSize = sizeof(CFStringRef); return 0;
    case kAudioObjectPropertyOwnedObjects:
        if (inObjectID == kObjectID_PlugIn) *outDataSize = sizeof(AudioObjectID);
        else if (inObjectID == kObjectID_Device) *outDataSize = StreamCountFor(a->mScope) * sizeof(AudioObjectID);
        else *outDataSize = 0;
        return 0;
    case kAudioPlugInPropertyDeviceList: *outDataSize = sizeof(AudioObjectID); return 0;
    case kAudioPlugInPropertyTranslateUIDToDevice: *outDataSize = sizeof(AudioObjectID); return 0;
    case kAudioDevicePropertyRelatedDevices: *outDataSize = sizeof(AudioObjectID); return 0;
    case kAudioDevicePropertyStreams: *outDataSize = StreamCountFor(a->mScope) * sizeof(AudioObjectID); return 0;
    case kAudioObjectPropertyControlList: *outDataSize = 0; return 0;
    case kAudioDevicePropertyNominalSampleRate: *outDataSize = sizeof(Float64); return 0;
    case kAudioDevicePropertyAvailableNominalSampleRates: *outDataSize = sizeof(AudioValueRange); return 0;
    case kAudioDevicePropertyPreferredChannelsForStereo: *outDataSize = 2 * sizeof(UInt32); return 0;
    case kAudioStreamPropertyVirtualFormat: case kAudioStreamPropertyPhysicalFormat:
        *outDataSize = sizeof(AudioStreamBasicDescription); return 0;
    case kAudioStreamPropertyAvailableVirtualFormats: case kAudioStreamPropertyAvailablePhysicalFormats:
        *outDataSize = sizeof(AudioStreamRangedDescription); return 0;
    default:
        *outDataSize = sizeof(UInt32); return 0;
    }
}

#pragma mark GetPropertyData

static OSStatus PV_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t pid, const AudioObjectPropertyAddress* a,
                                   UInt32 qSize, const void* qData, UInt32 inDataSize, UInt32* outDataSize, void* outData) {
    if (!PV_HasProperty(inDriver, inObjectID, pid, a) || outDataSize == NULL || outData == NULL) return kAudioHardwareUnknownPropertyError;
    switch (inObjectID) {
    case kObjectID_PlugIn:
        switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: WRITE(AudioClassID, kAudioObjectClassID);
        case kAudioObjectPropertyClass: WRITE(AudioClassID, kAudioPlugInClassID);
        case kAudioObjectPropertyOwner: WRITE(AudioObjectID, kAudioObjectUnknown);
        case kAudioObjectPropertyManufacturer: WRITE_CFSTRING(kManufacturer);
        case kAudioObjectPropertyOwnedObjects:
        case kAudioPlugInPropertyDeviceList:
            if (inDataSize < sizeof(AudioObjectID)) { *outDataSize = 0; return 0; }
            WRITE(AudioObjectID, kObjectID_Device);
        case kAudioPlugInPropertyTranslateUIDToDevice: {
            AudioObjectID id = kAudioObjectUnknown;
            if (qSize == sizeof(CFStringRef) && qData != NULL) {
                CFStringRef uid = *(const CFStringRef*)qData;
                CFStringRef ours = CFStringCreateWithCString(NULL, kDeviceUID, kCFStringEncodingUTF8);
                if (uid && CFStringCompare(uid, ours, 0) == kCFCompareEqualTo) id = kObjectID_Device;
                CFRelease(ours);
            }
            WRITE(AudioObjectID, id);
        }
        case kAudioPlugInPropertyResourceBundle: WRITE_CFSTRING("");
        }
        break;

    case kObjectID_Device:
        switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: WRITE(AudioClassID, kAudioObjectClassID);
        case kAudioObjectPropertyClass: WRITE(AudioClassID, kAudioDeviceClassID);
        case kAudioObjectPropertyOwner: WRITE(AudioObjectID, kObjectID_PlugIn);
        case kAudioObjectPropertyName: WRITE_CFSTRING(kDeviceName);
        case kAudioObjectPropertyManufacturer: WRITE_CFSTRING(kManufacturer);
        case kAudioDevicePropertyDeviceUID: WRITE_CFSTRING(kDeviceUID);
        case kAudioDevicePropertyModelUID: WRITE_CFSTRING(kDeviceModelUID);
        case kAudioDevicePropertyTransportType: WRITE(UInt32, kAudioDeviceTransportTypeVirtual);
        case kAudioDevicePropertyRelatedDevices: WRITE(AudioObjectID, kObjectID_Device);
        case kAudioDevicePropertyClockDomain: WRITE(UInt32, 0);
        case kAudioDevicePropertyDeviceIsAlive: WRITE(UInt32, 1);
        case kAudioDevicePropertyDeviceIsRunning: {
            pthread_mutex_lock(&gLock);
            UInt32 running = gIOCount > 0;
            pthread_mutex_unlock(&gLock);
            WRITE(UInt32, running);
        }
        // A microphone: may be the default input, never the default output or system sounds.
        case kAudioDevicePropertyDeviceCanBeDefaultDevice: WRITE(UInt32, a->mScope == kAudioObjectPropertyScopeInput ? 1 : 0);
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: WRITE(UInt32, 0);
        case kAudioDevicePropertyLatency: WRITE(UInt32, kLatency);
        case kAudioDevicePropertySafetyOffset: WRITE(UInt32, kSafetyOffset);
        case kAudioDevicePropertyIsHidden: WRITE(UInt32, 0);
        case kAudioDevicePropertyZeroTimeStampPeriod: WRITE(UInt32, kZeroPeriod);
        case kAudioDevicePropertyNominalSampleRate: WRITE(Float64, kSampleRate);
        case kAudioObjectPropertyControlList: *outDataSize = 0; return kAudioHardwareNoError;
        case kAudioDevicePropertyAvailableNominalSampleRates: {
            AudioValueRange r = { kSampleRate, kSampleRate };
            WRITE(AudioValueRange, r);
        }
        case kAudioDevicePropertyPreferredChannelsForStereo: {
            if (inDataSize < 2 * sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
            ((UInt32*)outData)[0] = 1; ((UInt32*)outData)[1] = 2;
            *outDataSize = 2 * sizeof(UInt32);
            return kAudioHardwareNoError;
        }
        case kAudioObjectPropertyOwnedObjects:
        case kAudioDevicePropertyStreams: {
            AudioObjectID ids[2]; UInt32 n = 0;
            if (a->mScope == kAudioObjectPropertyScopeGlobal || a->mScope == kAudioObjectPropertyScopeInput) ids[n++] = kObjectID_Stream_Input;
            if (a->mScope == kAudioObjectPropertyScopeGlobal || a->mScope == kAudioObjectPropertyScopeOutput) ids[n++] = kObjectID_Stream_Output;
            UInt32 fit = inDataSize / sizeof(AudioObjectID);
            if (n > fit) n = fit;
            memcpy(outData, ids, n * sizeof(AudioObjectID));
            *outDataSize = n * sizeof(AudioObjectID);
            return kAudioHardwareNoError;
        }
        }
        break;

    case kObjectID_Stream_Input:
    case kObjectID_Stream_Output: {
        bool input = inObjectID == kObjectID_Stream_Input;
        switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: WRITE(AudioClassID, kAudioObjectClassID);
        case kAudioObjectPropertyClass: WRITE(AudioClassID, kAudioStreamClassID);
        case kAudioObjectPropertyOwner: WRITE(AudioObjectID, kObjectID_Device);
        case kAudioObjectPropertyOwnedObjects: *outDataSize = 0; return kAudioHardwareNoError;
        case kAudioStreamPropertyIsActive: {
            pthread_mutex_lock(&gLock);
            UInt32 v = input ? gInputActive : gOutputActive;
            pthread_mutex_unlock(&gLock);
            WRITE(UInt32, v);
        }
        case kAudioStreamPropertyDirection: WRITE(UInt32, input ? 1 : 0);
        case kAudioStreamPropertyTerminalType: WRITE(UInt32, input ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeSpeaker);
        case kAudioStreamPropertyStartingChannel: WRITE(UInt32, 1);
        case kAudioStreamPropertyLatency: WRITE(UInt32, kLatency);
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat: WRITE(AudioStreamBasicDescription, StreamFormat());
        case kAudioStreamPropertyAvailableVirtualFormats:
        case kAudioStreamPropertyAvailablePhysicalFormats: {
            if (inDataSize < sizeof(AudioStreamRangedDescription)) { *outDataSize = 0; return kAudioHardwareNoError; }
            AudioStreamRangedDescription r;
            r.mFormat = StreamFormat();
            r.mSampleRateRange.mMinimum = kSampleRate;
            r.mSampleRateRange.mMaximum = kSampleRate;
            WRITE(AudioStreamRangedDescription, r);
        }
        }
        break;
    }
    }
    return kAudioHardwareUnknownPropertyError;
}

#pragma mark SetPropertyData

static OSStatus PV_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t pid, const AudioObjectPropertyAddress* a,
                                   UInt32 qSize, const void* qData, UInt32 inDataSize, const void* inData) {
    (void)qSize; (void)qData;
    if (!PV_HasProperty(inDriver, inObjectID, pid, a) || inData == NULL) return kAudioHardwareUnknownPropertyError;
    if (IsStream(inObjectID) && a->mSelector == kAudioStreamPropertyIsActive) {
        if (inDataSize != sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
        pthread_mutex_lock(&gLock);
        if (inObjectID == kObjectID_Stream_Input) gInputActive = *(const UInt32*)inData != 0;
        else gOutputActive = *(const UInt32*)inData != 0;
        pthread_mutex_unlock(&gLock);
        return kAudioHardwareNoError;
    }
    if (IsStream(inObjectID) && (a->mSelector == kAudioStreamPropertyVirtualFormat || a->mSelector == kAudioStreamPropertyPhysicalFormat)) {
        if (inDataSize != sizeof(AudioStreamBasicDescription)) return kAudioHardwareBadPropertySizeError;
        const AudioStreamBasicDescription* f = inData;
        AudioStreamBasicDescription ours = StreamFormat();
        // Only the one format exists.
        return (f->mSampleRate == ours.mSampleRate && f->mChannelsPerFrame == ours.mChannelsPerFrame && f->mFormatID == ours.mFormatID)
            ? kAudioHardwareNoError : kAudioDeviceUnsupportedFormatError;
    }
    if (inObjectID == kObjectID_Device && a->mSelector == kAudioDevicePropertyNominalSampleRate) {
        if (inDataSize != sizeof(Float64)) return kAudioHardwareBadPropertySizeError;
        return *(const Float64*)inData == kSampleRate ? kAudioHardwareNoError : kAudioHardwareIllegalOperationError;
    }
    return kAudioHardwareUnsupportedOperationError;
}

#pragma mark IO

static OSStatus PV_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gLock);
    if (gIOCount == 0) {
        gNumberTimeStamps = 0;
        gAnchorHostTime = mach_absolute_time();
        for (UInt32 i = 0; i < kRingFrames; i++) gStamp[i] = -1;
    }
    gIOCount++;
    pthread_mutex_unlock(&gLock);
    return kAudioHardwareNoError;
}

static OSStatus PV_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gLock);
    if (gIOCount > 0) gIOCount--;
    pthread_mutex_unlock(&gLock);
    return kAudioHardwareNoError;
}

static OSStatus PV_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID,
                                    Float64* outSampleTime, UInt64* outHostTime, UInt64* outSeed) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gLock);
    UInt64 now = mach_absolute_time();
    Float64 ticksPerPeriod = gHostTicksPerFrame * kZeroPeriod;
    Float64 elapsed = (Float64)(now - gAnchorHostTime);
    UInt64 periods = (UInt64)(elapsed / ticksPerPeriod);
    if (periods > gNumberTimeStamps) gNumberTimeStamps = periods;
    *outSampleTime = (Float64)(gNumberTimeStamps * kZeroPeriod);
    *outHostTime = gAnchorHostTime + (UInt64)((Float64)gNumberTimeStamps * ticksPerPeriod);
    *outSeed = 1;
    pthread_mutex_unlock(&gLock);
    return kAudioHardwareNoError;
}

static OSStatus PV_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID,
                                     Boolean* outWillDo, Boolean* outWillDoInPlace) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    *outWillDo = inOperationID == kAudioServerPlugInIOOperationReadInput || inOperationID == kAudioServerPlugInIOOperationWriteMix;
    *outWillDoInPlace = true;
    return kAudioHardwareNoError;
}

static OSStatus PV_BeginIOOperation(AudioServerPlugInDriverRef d, AudioObjectID id, UInt32 c, UInt32 op, UInt32 n, const AudioServerPlugInIOCycleInfo* i) {
    (void)c; (void)op; (void)n; (void)i;
    return (d == gDriverRef && id == kObjectID_Device) ? kAudioHardwareNoError : kAudioHardwareBadObjectError;
}

static OSStatus PV_EndIOOperation(AudioServerPlugInDriverRef d, AudioObjectID id, UInt32 c, UInt32 op, UInt32 n, const AudioServerPlugInIOCycleInfo* i) {
    (void)c; (void)op; (void)n; (void)i;
    return (d == gDriverRef && id == kObjectID_Device) ? kAudioHardwareNoError : kAudioHardwareBadObjectError;
}

/// Output (WriteMix): the frames go into the ring at their sample time. Input (ReadInput): each
/// frame comes from the ring only if it was written for exactly that time, else silence.
static OSStatus PV_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, AudioObjectID inStreamObjectID, UInt32 inClientID,
                                 UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo,
                                 void* ioMainBuffer, void* ioSecondaryBuffer) {
    (void)inClientID; (void)inStreamObjectID; (void)ioSecondaryBuffer;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    Float32* buffer = (Float32*)ioMainBuffer;
    if (buffer == NULL) return kAudioHardwareNoError;
    if (inOperationID == kAudioServerPlugInIOOperationWriteMix) {
        Float64 t0 = inIOCycleInfo->mOutputTime.mSampleTime;
        for (UInt32 f = 0; f < inIOBufferFrameSize; f++) {
            Float64 t = t0 + f;
            UInt64 slot = (UInt64)fmod(t, (Float64)kRingFrames);
            memcpy(&gRing[slot * kChannels], &buffer[f * kChannels], kBytesPerFrame);
            gStamp[slot] = t;
        }
    } else if (inOperationID == kAudioServerPlugInIOOperationReadInput) {
        Float64 t0 = inIOCycleInfo->mInputTime.mSampleTime;
        for (UInt32 f = 0; f < inIOBufferFrameSize; f++) {
            Float64 t = t0 + f;
            UInt64 slot = (UInt64)fmod(t, (Float64)kRingFrames);
            if (gStamp[slot] == t) memcpy(&buffer[f * kChannels], &gRing[slot * kChannels], kBytesPerFrame);
            else memset(&buffer[f * kChannels], 0, kBytesPerFrame);
        }
    }
    return kAudioHardwareNoError;
}
