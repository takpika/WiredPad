// The iPad as a sound output of the Mac, with a volume that macOS's own slider and keys move.
//
// Core Audio loads this from /Library/Audio/Plug-Ins/HAL into a sandboxed process of its own. It
// only shows the device and keeps its volume: WiredPad asks for the device while an iPad is
// connected, and the device goes when WiredPad asks, or quits. The sound itself is thrown away
// here, and cannot be read back. WiredPad takes it with a tap, as macOS allows it to with the
// Screen Recording permission, and passes the volume on to the iPad.

#include <CoreAudio/AudioServerPlugIn.h>
#include <mach/mach_time.h>
#include <pthread.h>

// Set by WiredPad on the plug-in object: a dictionary with "uid" and "name" to show the device,
// or an empty one to remove it.
enum { kDeviceProperty = 'wpdv' };

enum { kSampleRate = 48000, kPeriod = 16384, kMaximumNameLength = 128 };
static const Float32 kMinimumDecibels = -64;

// Each time the device is shown it is a new object, eight identifiers after the last, so that
// nothing meant for the old one reaches it.
enum { kDevice, kStream, kVolume, kMute, kObjectCount, kObjectStride = 8 };

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static AudioServerPlugInHostRef host;
static AudioObjectID device;  // 0 while there is none
static AudioObjectID lastDevice;
static CFStringRef deviceUID, deviceName;
static pid_t owner;
static Float32 volume = 0.5;
static UInt32 muted;
static UInt32 running;
static UInt64 anchor;
static Float64 ticksPerFrame;

static void changed(AudioObjectID object, UInt32 count, const AudioObjectPropertyAddress *addresses) {
    host->PropertiesChanged(host, object, count, addresses);
}

static void deviceListChanged(void) {
    static const AudioObjectPropertyAddress lists[] = {
        { kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
        { kAudioObjectPropertyOwnedObjects, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
    };
    // Core Audio asks for the list at once, so not from inside one of its calls.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        changed(kAudioObjectPlugInObject, 2, lists);
    });
}

// With the lock held.
static void removeDevice(void) {
    if (!device) return;
    device = 0;
    owner = 0;
    running = 0;
    CFRelease(deviceUID);
    CFRelease(deviceName);
    deviceUID = deviceName = NULL;
    deviceListChanged();
}

static CFStringRef text(CFDictionaryRef dictionary, CFStringRef key) {
    CFTypeRef value = CFDictionaryGetValue(dictionary, key);
    if (!value || CFGetTypeID(value) != CFStringGetTypeID()) return NULL;
    CFIndex length = CFStringGetLength(value);
    return length > 0 && length <= kMaximumNameLength ? value : NULL;
}

static OSStatus setDevice(CFTypeRef value, pid_t client) {
    if (!value || CFGetTypeID(value) != CFDictionaryGetTypeID()) return kAudioHardwareIllegalOperationError;
    CFStringRef uid = text(value, CFSTR("uid")), name = text(value, CFSTR("name"));
    pthread_mutex_lock(&lock);
    if (uid && name && device && CFEqual(uid, deviceUID)) {
        // Core Audio does not take a second device with an identifier it still knows, so the
        // device stays and has a new owner.
        static const AudioObjectPropertyAddress address = {
            kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain,
        };
        AudioObjectID renamed = CFEqual(name, deviceName) ? 0 : device;
        CFRelease(deviceName);
        deviceName = CFStringCreateCopy(NULL, name);
        owner = client;
        if (renamed) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ changed(renamed, 1, &address); });
    } else if (uid && name) {
        removeDevice();
        deviceUID = CFStringCreateCopy(NULL, uid);
        deviceName = CFStringCreateCopy(NULL, name);
        device = lastDevice += kObjectStride;
        owner = client;
        muted = 0;
        deviceListChanged();
    } else if (client == owner) {
        removeDevice();
    }
    pthread_mutex_unlock(&lock);
    return noErr;
}

// MARK: Answers

// Every property is answered by one of these. Without `data`, only the size is wanted.
typedef struct {
    UInt32 capacity;
    UInt32 *size;
    void *data;
} Answer;

static OSStatus answer(Answer to, const void *value, UInt32 size) {
    if (to.data) {
        if (to.capacity < size) return kAudioHardwareBadPropertySizeError;
        memcpy(to.data, value, size);
    }
    *to.size = size;
    return noErr;
}

static OSStatus answerNumber(Answer to, UInt32 value) { return answer(to, &value, sizeof value); }

static OSStatus answerText(Answer to, CFStringRef value) {
    if (to.data && to.capacity >= sizeof value) CFRetain(value);
    return answer(to, &value, sizeof value);
}

// As many of the items as there is room for.
static OSStatus answerList(Answer to, const void *items, UInt32 count, UInt32 itemSize) {
    if (to.data && count > to.capacity / itemSize) count = to.capacity / itemSize;
    return answer(to, items, count * itemSize);
}

static AudioStreamBasicDescription format(void) {
    return (AudioStreamBasicDescription){
        .mSampleRate = kSampleRate, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagsNativeFloatPacked, .mBytesPerPacket = 8, .mFramesPerPacket = 1,
        .mBytesPerFrame = 8, .mChannelsPerFrame = 2, .mBitsPerChannel = 32,
    };
}

static Float32 clamped(Float32 value, Float32 low, Float32 high) {
    return value >= low ? (value <= high ? value : high) : low;  // NaN becomes low
}
static Float32 decibels(Float32 scalar) { return kMinimumDecibels * (1 - clamped(scalar, 0, 1)); }
static Float32 scalar(Float32 decibels) { return 1 - clamped(decibels, kMinimumDecibels, 0) / kMinimumDecibels; }

// MARK: Properties, with the lock held

static OSStatus plugInProperty(const AudioObjectPropertyAddress *address, UInt32 qualifierSize, const void *qualifier, Answer to) {
    switch (address->mSelector) {
    case kAudioObjectPropertyBaseClass: return answerNumber(to, kAudioObjectClassID);
    case kAudioObjectPropertyClass: return answerNumber(to, kAudioPlugInClassID);
    case kAudioObjectPropertyOwner: return answerNumber(to, kAudioObjectUnknown);
    case kAudioObjectPropertyManufacturer: return answerText(to, CFSTR("WiredPad"));
    case kAudioObjectPropertyOwnedObjects:
    case kAudioPlugInPropertyDeviceList: return answerList(to, &device, device ? 1 : 0, sizeof device);
    case kAudioPlugInPropertyBoxList: return answerList(to, NULL, 0, sizeof(AudioObjectID));
    case kAudioPlugInPropertyTranslateUIDToBox: return answerNumber(to, kAudioObjectUnknown);
    case kAudioPlugInPropertyTranslateUIDToDevice: {
        if (!to.data) return answerNumber(to, 0);
        if (qualifierSize != sizeof(CFStringRef) || !qualifier) return kAudioHardwareBadPropertySizeError;
        CFStringRef uid = *(const CFStringRef *)qualifier;
        return answerNumber(to, device && uid && CFEqual(uid, deviceUID) ? device : kAudioObjectUnknown);
    }
    case kAudioPlugInPropertyResourceBundle: return answerText(to, CFSTR(""));
    case kAudioObjectPropertyCustomPropertyInfoList: {
        AudioServerPlugInCustomPropertyInfo info = {
            kDeviceProperty, kAudioServerPlugInCustomPropertyDataTypeCFPropertyList, kAudioServerPlugInCustomPropertyDataTypeNone,
        };
        return answerList(to, &info, 1, sizeof info);
    }
    case kDeviceProperty: {
        if (!to.data) return answer(to, NULL, sizeof(CFPropertyListRef));
        if (to.capacity < sizeof(CFPropertyListRef)) return kAudioHardwareBadPropertySizeError;
        const void *keys[] = { CFSTR("uid"), CFSTR("name") }, *values[] = { deviceUID, deviceName };
        CFDictionaryRef shown = CFDictionaryCreate(NULL, keys, values, device ? 2 : 0,
                                                   &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        return answer(to, &shown, sizeof shown);
    }
    }
    return kAudioHardwareUnknownPropertyError;
}

static OSStatus deviceProperty(const AudioObjectPropertyAddress *address, Answer to) {
    bool output = address->mScope != kAudioObjectPropertyScopeInput;
    AudioObjectID parts[] = { device + kStream, device + kVolume, device + kMute };
    switch (address->mSelector) {
    case kAudioObjectPropertyBaseClass: return answerNumber(to, kAudioObjectClassID);
    case kAudioObjectPropertyClass: return answerNumber(to, kAudioDeviceClassID);
    case kAudioObjectPropertyOwner: return answerNumber(to, kAudioObjectPlugInObject);
    case kAudioObjectPropertyName: return answerText(to, deviceName);
    case kAudioObjectPropertyManufacturer: return answerText(to, CFSTR("WiredPad"));
    case kAudioObjectPropertyOwnedObjects: return answerList(to, parts, output ? 3 : 0, sizeof *parts);
    case kAudioDevicePropertyStreams: return answerList(to, parts, output ? 1 : 0, sizeof *parts);
    case kAudioObjectPropertyControlList: return answerList(to, parts + 1, 2, sizeof *parts);
    case kAudioDevicePropertyDeviceUID: return answerText(to, deviceUID);
    case kAudioDevicePropertyModelUID: return answerText(to, CFSTR("WiredPad"));
    case kAudioDevicePropertyTransportType: return answerNumber(to, kAudioDeviceTransportTypeVirtual);
    case kAudioDevicePropertyRelatedDevices: return answerList(to, &device, 1, sizeof device);
    case kAudioDevicePropertyClockDomain:
    case kAudioDevicePropertyLatency:
    case kAudioDevicePropertySafetyOffset:
    case kAudioDevicePropertyIsHidden: return answerNumber(to, 0);
    case kAudioDevicePropertyDeviceIsAlive: return answerNumber(to, 1);
    case kAudioDevicePropertyDeviceIsRunning: return answerNumber(to, running > 0);
    case kAudioDevicePropertyDeviceCanBeDefaultDevice:
    case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: return answerNumber(to, output);
    case kAudioDevicePropertyNominalSampleRate: {
        Float64 rate = kSampleRate;
        return answer(to, &rate, sizeof rate);
    }
    case kAudioDevicePropertyAvailableNominalSampleRates: {
        AudioValueRange range = { kSampleRate, kSampleRate };
        return answerList(to, &range, 1, sizeof range);
    }
    // The time stamps are exact. Filtered, as they are otherwise, the tap would start later.
    case kAudioDevicePropertyClockAlgorithm: return answerNumber(to, kAudioDeviceClockAlgorithmRaw);
    case kAudioDevicePropertyZeroTimeStampPeriod: return answerNumber(to, kPeriod);
    case kAudioDevicePropertyPreferredChannelsForStereo: {
        UInt32 channels[] = { 1, 2 };
        return answer(to, channels, sizeof channels);
    }
    case kAudioDevicePropertyPreferredChannelLayout: {
        AudioChannelLayout layout = { .mChannelLayoutTag = kAudioChannelLayoutTag_Stereo };
        return answer(to, &layout, offsetof(AudioChannelLayout, mChannelDescriptions));
    }
    }
    return kAudioHardwareUnknownPropertyError;
}

static OSStatus streamProperty(const AudioObjectPropertyAddress *address, Answer to) {
    switch (address->mSelector) {
    case kAudioObjectPropertyBaseClass: return answerNumber(to, kAudioObjectClassID);
    case kAudioObjectPropertyClass: return answerNumber(to, kAudioStreamClassID);
    case kAudioObjectPropertyOwner: return answerNumber(to, device);
    case kAudioObjectPropertyOwnedObjects: return answerList(to, NULL, 0, sizeof(AudioObjectID));
    case kAudioStreamPropertyIsActive: return answerNumber(to, 1);
    case kAudioStreamPropertyDirection: return answerNumber(to, 0);
    case kAudioStreamPropertyTerminalType: return answerNumber(to, kAudioStreamTerminalTypeSpeaker);
    case kAudioStreamPropertyStartingChannel: return answerNumber(to, 1);
    case kAudioStreamPropertyLatency: return answerNumber(to, 0);
    case kAudioStreamPropertyVirtualFormat:
    case kAudioStreamPropertyPhysicalFormat: {
        AudioStreamBasicDescription only = format();
        return answer(to, &only, sizeof only);
    }
    case kAudioStreamPropertyAvailableVirtualFormats:
    case kAudioStreamPropertyAvailablePhysicalFormats: {
        AudioStreamRangedDescription only = { format(), { kSampleRate, kSampleRate } };
        return answerList(to, &only, 1, sizeof only);
    }
    }
    return kAudioHardwareUnknownPropertyError;
}

static OSStatus controlProperty(bool isVolume, const AudioObjectPropertyAddress *address, Answer to) {
    switch (address->mSelector) {
    case kAudioObjectPropertyBaseClass: return answerNumber(to, isVolume ? kAudioLevelControlClassID : kAudioBooleanControlClassID);
    case kAudioObjectPropertyClass: return answerNumber(to, isVolume ? kAudioVolumeControlClassID : kAudioMuteControlClassID);
    case kAudioObjectPropertyOwner: return answerNumber(to, device);
    case kAudioObjectPropertyOwnedObjects: return answerList(to, NULL, 0, sizeof(AudioObjectID));
    case kAudioControlPropertyScope: return answerNumber(to, kAudioObjectPropertyScopeOutput);
    case kAudioControlPropertyElement: return answerNumber(to, kAudioObjectPropertyElementMain);
    }
    if (!isVolume) {
        return address->mSelector == kAudioBooleanControlPropertyValue ? answerNumber(to, muted) : kAudioHardwareUnknownPropertyError;
    }
    Float32 value;
    switch (address->mSelector) {
    case kAudioLevelControlPropertyScalarValue: return answer(to, &volume, sizeof volume);
    case kAudioLevelControlPropertyDecibelValue:
        value = decibels(volume);
        return answer(to, &value, sizeof value);
    case kAudioLevelControlPropertyDecibelRange: {
        AudioValueRange range = { kMinimumDecibels, 0 };
        return answer(to, &range, sizeof range);
    }
    // These two turn the value they are given into the other kind.
    case kAudioLevelControlPropertyConvertScalarToDecibels:
    case kAudioLevelControlPropertyConvertDecibelsToScalar:
        value = 0;
        if (to.data && to.capacity >= sizeof value) memcpy(&value, to.data, sizeof value);
        value = address->mSelector == kAudioLevelControlPropertyConvertScalarToDecibels ? decibels(value) : scalar(value);
        return answer(to, &value, sizeof value);
    }
    return kAudioHardwareUnknownPropertyError;
}

static OSStatus property(AudioObjectID object, const AudioObjectPropertyAddress *address, UInt32 qualifierSize, const void *qualifier, Answer to) {
    pthread_mutex_lock(&lock);
    OSStatus result = kAudioHardwareBadObjectError;
    if (object == kAudioObjectPlugInObject) {
        result = plugInProperty(address, qualifierSize, qualifier, to);
    } else if (device && object >= device && object < device + kObjectCount) {
        switch (object - device) {
        case kDevice: result = deviceProperty(address, to); break;
        case kStream: result = streamProperty(address, to); break;
        default: result = controlProperty(object - device == kVolume, address, to); break;
        }
    }
    pthread_mutex_unlock(&lock);
    return result;
}

static OSStatus getPropertyDataSize(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t client, const AudioObjectPropertyAddress *address, UInt32 qualifierSize, const void *qualifier, UInt32 *size) {
    return property(object, address, qualifierSize, qualifier, (Answer){ 0, size, NULL });
}

static OSStatus getPropertyData(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t client, const AudioObjectPropertyAddress *address, UInt32 qualifierSize, const void *qualifier, UInt32 capacity, UInt32 *size, void *data) {
    return property(object, address, qualifierSize, qualifier, (Answer){ capacity, size, data });
}

static Boolean hasProperty(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t client, const AudioObjectPropertyAddress *address) {
    UInt32 size;
    return property(object, address, 0, NULL, (Answer){ 0, &size, NULL }) == noErr;
}

static OSStatus isPropertySettable(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t client, const AudioObjectPropertyAddress *address, Boolean *settable) {
    if (!hasProperty(driver, object, client, address)) return kAudioHardwareUnknownPropertyError;
    switch (address->mSelector) {
    case kDeviceProperty:
    case kAudioDevicePropertyNominalSampleRate:
    case kAudioStreamPropertyVirtualFormat:
    case kAudioStreamPropertyPhysicalFormat:
    case kAudioLevelControlPropertyScalarValue:
    case kAudioLevelControlPropertyDecibelValue:
    case kAudioBooleanControlPropertyValue: *settable = true; break;
    default: *settable = false;
    }
    return noErr;
}

static OSStatus setVolume(AudioObjectID object, Float32 value) {
    static const AudioObjectPropertyAddress addresses[] = {
        { kAudioLevelControlPropertyScalarValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
        { kAudioLevelControlPropertyDecibelValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
    };
    pthread_mutex_lock(&lock);
    bool differs = volume != value;
    volume = value;
    pthread_mutex_unlock(&lock);
    if (differs) changed(object, 2, addresses);
    return noErr;
}

static OSStatus setMuted(AudioObjectID object, UInt32 value) {
    static const AudioObjectPropertyAddress address = {
        kAudioBooleanControlPropertyValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain,
    };
    pthread_mutex_lock(&lock);
    bool differs = muted != value;
    muted = value;
    pthread_mutex_unlock(&lock);
    if (differs) changed(object, 1, &address);
    return noErr;
}

static OSStatus setPropertyData(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t client, const AudioObjectPropertyAddress *address, UInt32 qualifierSize, const void *qualifier, UInt32 size, const void *data) {
    Boolean settable;
    OSStatus result = isPropertySettable(driver, object, client, address, &settable);
    if (result != noErr) return result;
    if (!settable) return kAudioHardwareUnsupportedOperationError;
    UInt32 expected;
    result = getPropertyDataSize(driver, object, client, address, 0, NULL, &expected);
    if (result != noErr) return result;
    if (size != expected || !data) return kAudioHardwareBadPropertySizeError;
    switch (address->mSelector) {
    case kDeviceProperty: return setDevice(*(const CFTypeRef *)data, client);
    // There is one format, which may be chosen.
    case kAudioDevicePropertyNominalSampleRate:
        return *(const Float64 *)data == kSampleRate ? noErr : kAudioHardwareIllegalOperationError;
    case kAudioStreamPropertyVirtualFormat:
    case kAudioStreamPropertyPhysicalFormat: {
        AudioStreamBasicDescription only = format();
        return memcmp(data, &only, sizeof only) == 0 ? noErr : kAudioDeviceUnsupportedFormatError;
    }
    case kAudioLevelControlPropertyScalarValue: return setVolume(object, clamped(*(const Float32 *)data, 0, 1));
    case kAudioLevelControlPropertyDecibelValue: return setVolume(object, scalar(*(const Float32 *)data));
    case kAudioBooleanControlPropertyValue: return setMuted(object, *(const UInt32 *)data != 0);
    }
    return kAudioHardwareUnknownPropertyError;
}

// MARK: Playing

static OSStatus startIO(AudioServerPlugInDriverRef driver, AudioObjectID object, UInt32 client) {
    pthread_mutex_lock(&lock);
    bool exists = device && object == device;
    if (exists) running++;
    pthread_mutex_unlock(&lock);
    return exists ? noErr : kAudioHardwareBadObjectError;
}

static OSStatus stopIO(AudioServerPlugInDriverRef driver, AudioObjectID object, UInt32 client) {
    pthread_mutex_lock(&lock);
    if (device && object == device && running > 0) running--;
    pthread_mutex_unlock(&lock);
    return noErr;
}

// There is no hardware to follow, so the Mac's own clock is the device's. It runs all the time:
// were it to start with each sound, the tap would hear nothing of the first second.
static OSStatus getZeroTimeStamp(AudioServerPlugInDriverRef driver, AudioObjectID object, UInt32 client, Float64 *sampleTime, UInt64 *hostTime, UInt64 *seed) {
    Float64 ticks = ticksPerFrame * kPeriod;
    UInt64 periods = (UInt64)((mach_absolute_time() - anchor) / ticks);
    *sampleTime = (Float64)periods * kPeriod;
    *hostTime = anchor + (UInt64)(periods * ticks);
    *seed = 1;
    return noErr;
}

static OSStatus willDoIOOperation(AudioServerPlugInDriverRef driver, AudioObjectID object, UInt32 client, UInt32 operation, Boolean *will, Boolean *inPlace) {
    *will = operation == kAudioServerPlugInIOOperationWriteMix;
    *inPlace = true;
    return noErr;
}

static OSStatus ioOperation(AudioServerPlugInDriverRef driver, AudioObjectID object, UInt32 client, UInt32 operation, UInt32 frames, const AudioServerPlugInIOCycleInfo *cycle) {
    return noErr;
}

static OSStatus doIOOperation(AudioServerPlugInDriverRef driver, AudioObjectID object, AudioObjectID stream, UInt32 client, UInt32 operation, UInt32 frames, const AudioServerPlugInIOCycleInfo *cycle, void *main, void *secondary) {
    return noErr;
}

// MARK: The plug-in

static OSStatus initialize(AudioServerPlugInDriverRef driver, AudioServerPlugInHostRef newHost) {
    host = newHost;
    mach_timebase_info_data_t base;
    mach_timebase_info(&base);
    ticksPerFrame = 1e9 / kSampleRate * base.denom / base.numer;
    anchor = mach_absolute_time();
    return noErr;
}

static OSStatus createDevice(AudioServerPlugInDriverRef driver, CFDictionaryRef description, const AudioServerPlugInClientInfo *client, AudioObjectID *object) {
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus destroyDevice(AudioServerPlugInDriverRef driver, AudioObjectID object) {
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus addDeviceClient(AudioServerPlugInDriverRef driver, AudioObjectID object, const AudioServerPlugInClientInfo *client) {
    return noErr;
}

static OSStatus removeDeviceClient(AudioServerPlugInDriverRef driver, AudioObjectID object, const AudioServerPlugInClientInfo *client) {
    pthread_mutex_lock(&lock);
    // WiredPad has quit.
    if (device && object == device && client->mProcessID == owner) removeDevice();
    pthread_mutex_unlock(&lock);
    return noErr;
}

static OSStatus configurationChange(AudioServerPlugInDriverRef driver, AudioObjectID object, UInt64 action, void *info) {
    return noErr;
}

static HRESULT queryInterface(void *driver, REFIID uuid, LPVOID *interface);
static ULONG reference(void *driver) { return 1; }  // There is one, for good.

static AudioServerPlugInDriverInterface interface = {
    NULL, queryInterface, reference, reference, initialize, createDevice, destroyDevice, addDeviceClient,
    removeDeviceClient, configurationChange, configurationChange, hasProperty, isPropertySettable,
    getPropertyDataSize, getPropertyData, setPropertyData, startIO, stopIO, getZeroTimeStamp,
    willDoIOOperation, ioOperation, doIOOperation, ioOperation,
};
static AudioServerPlugInDriverInterface *interfacePointer = &interface;

static HRESULT queryInterface(void *driver, REFIID uuid, LPVOID *result) {
    CFUUIDRef wanted = CFUUIDCreateFromUUIDBytes(NULL, uuid);
    bool known = CFEqual(wanted, IUnknownUUID) || CFEqual(wanted, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(wanted);
    *result = known ? &interfacePointer : NULL;
    return known ? S_OK : E_NOINTERFACE;
}

// Named in Info.plist.
__attribute__((visibility("default")))
void *WiredPadAudioCreate(CFAllocatorRef allocator, CFUUIDRef type) {
    return CFEqual(type, kAudioServerPlugInTypeUUID) ? &interfacePointer : NULL;
}
