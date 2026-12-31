#include "WiredPadDevices.h"
#include "WiredPadDevice.h"
#include "WiredPadDeviceClient.h"
#include "DriverCalls.h"
#include "Older.h"
#include <DriverKit/IOLib.h>
#include <DriverKit/IOBufferMemoryDescriptor.h>
#include <DriverKit/IOMemoryMap.h>
#include <DriverKit/IODispatchQueue.h>
#include <DriverKit/OSArray.h>
#include <DriverKit/OSBoolean.h>
#include <DriverKit/OSData.h>
#include <DriverKit/OSNumber.h>
#include <DriverKit/OSDictionary.h>
#include <DriverKit/OSSerialization.h>
#include <DriverKit/OSString.h>
#include <HIDDriverKit/IOHIDDeviceKeys.h>
#include <os/log.h>
#include <string.h>

namespace {
/// The touch screen's report, the longest, has 62 bytes.
constexpr uint32_t longestReport = 256;
constexpr uint32_t mostQuestions = 8;
/// News is 16 numbers, and a report's bytes begin at the fifth.
constexpr uint32_t newsCount = 16, newsBytesFrom = 4;

struct Question {
    uint64_t number;
    IOMemoryDescriptor *report;
    OSAction *action;
};

/// Keeps others out for the few instructions of a scope. DriverKit has no lock of its own on
/// macOS 10.15.
class Guard {
public:
    explicit Guard(bool &locked) : locked(locked) {
        while (__atomic_test_and_set(&locked, __ATOMIC_ACQUIRE)) {}
    }
    ~Guard() { __atomic_clear(&locked, __ATOMIC_RELEASE); }
    Guard(const Guard &) = delete;
private:
    bool &locked;
};
}

// MARK: - What the app opens

kern_return_t IMPL(WiredPadDevices, Start) {
    const kern_return_t result = Start(provider, SUPERDISPATCH);
    return result == kIOReturnSuccess ? RegisterService() : result;
}

kern_return_t IMPL(WiredPadDevices, NewUserClient) {
    IOService *made = nullptr;
    const kern_return_t result = Create(this, "DeviceClient", &made);
    if (result != kIOReturnSuccess) {
        os_log(OS_LOG_DEFAULT, "WiredPadDevices no client 0x%x", result);
        return result;
    }
    *userClient = OSDynamicCast(IOUserClient, made);
    if (*userClient) return kIOReturnSuccess;
    made->release();
    return kIOReturnError;
}

// MARK: - A connection

struct WiredPadDeviceClient_IVars {
    IOService *provider;
    bool isOurApp;
    /// Guards the device, the listener and the questions.
    bool locked;
    OSDictionary *description;
    WiredPadDevice *device;
    IOBufferMemoryDescriptor *report;
    uint8_t *reportBytes;
    OSAction *listener;
    Question questions[mostQuestions];
    uint64_t lastQuestion;
};

bool WiredPadDeviceClient::init() {
    if (!super::init()) return false;
    ivars = IONewZero(WiredPadDeviceClient_IVars, 1);
    return ivars != nullptr;
}

void WiredPadDeviceClient::free() {
    if (ivars) {
        OSSafeReleaseNULL(ivars->description);
        OSSafeReleaseNULL(ivars->report);
        IODelete(ivars, WiredPadDeviceClient_IVars, 1);
    }
    super::free();
}

kern_return_t IMPL(WiredPadDeviceClient, Start) {
    // Stays as long as this does.
    ivars->provider = provider;
    // The app's calls come on the usual queue. Newer macOS sees to that itself, but 10.15 ends a driver
    // that gave their queue's name none.
    IODispatchQueue *queue = nullptr;
    kern_return_t result = CopyDispatchQueue(kIOServiceDefaultQueueName, &queue);
    if (result == kIOReturnSuccess) result = SetDispatchQueue(kIOUserClientQueueNameExternalMethod, queue);
    OSSafeReleaseNULL(queue);
    if (result != kIOReturnSuccess) {
        os_log(OS_LOG_DEFAULT, "WiredPadDevices no queue 0x%x", result);
        return result;
    }
    return Start(provider, SUPERDISPATCH);
}

kern_return_t IMPL(WiredPadDeviceClient, Stop) {
    // Nobody is left to answer, and macOS waits for an answer it was promised.
    Question open[mostQuestions];
    OSAction *listener;
    WiredPadDevice *device;
    {
        Guard guard(ivars->locked);
        memcpy(open, ivars->questions, sizeof(open));
        memset(ivars->questions, 0, sizeof(ivars->questions));
        listener = ivars->listener;
        ivars->listener = nullptr;
        device = ivars->device;
        ivars->device = nullptr;
    }
    for (Question &question : open) {
        if (!question.action) continue;
        if (device) device->CompleteReport(question.action, kIOReturnAborted, 0);
        question.action->release();
        question.report->release();
    }
    OSSafeReleaseNULL(listener);
    OSSafeReleaseNULL(device);
    return Stop(provider, SUPERDISPATCH);
}

/// Whether this is the app the driver came with. Apple allows a release's app this very driver, and
/// macOS lets no other app this far. A development driver is open to every app on the Mac, so it turns
/// away those of another team or name than it was built for. Anyone can claim a name, but macOS starts
/// no app that claims a team without a profile of that team. Up to macOS 12 a driver cannot read an
/// app's entitlements, so that only a release works there.
bool WiredPadDeviceClient::isOurApp() {
    OSDictionary *entitlements = nullptr, *properties = nullptr;
    if (ivars->provider->CopyProperties(&properties) != kIOReturnSuccess || !properties) return false;
    OSObject *const named = properties->getObject("WiredPadApp");
    OSString *const app = named ? OSDynamicCast(OSString, named) : nullptr;
    // macOS 10.15 counts the zero at a string's end, so an empty one has a length of 1 there.
    bool isOurs = !app || app->getLength() == 0 || app->getCStringNoCopy()[0] == 0;
    if (!isOurs && copyClientEntitlements
        && copyClientEntitlements(this, &entitlements, nullptr) == kIOReturnSuccess && entitlements) {
        OSString *const name = OSDynamicCast(OSString, entitlements->getObject("com.apple.application-identifier"));
        OSString *const team = OSDynamicCast(OSString, entitlements->getObject("com.apple.developer.team-identifier"));
        if (name && team && team->getLength() > 0 && app->getLength() > team->getLength() + 1) {
            const char *const wanted = app->getCStringNoCopy();
            isOurs = app->isEqualTo(name) && wanted[team->getLength()] == '.'
                && strncmp(wanted, team->getCStringNoCopy(), team->getLength()) == 0;
        }
    }
    OSSafeReleaseNULL(entitlements);
    OSSafeReleaseNULL(properties);
    return isOurs;
}

kern_return_t WiredPadDeviceClient::ExternalMethod(uint64_t selector, IOUserClientMethodArguments *arguments,
                                                   const IOUserClientMethodDispatch *, OSObject *, void *) {
    if (!ivars->isOurApp && !(ivars->isOurApp = isOurApp())) {
        os_log(OS_LOG_DEFAULT, "WiredPadDevices turned another app away");
        return kIOReturnNotPermitted;
    }
    OSData *const structure = arguments->structureInput;
    switch (selector) {
    case WiredPadDriverListen: {
        if (!arguments->completion) return kIOReturnBadArgument;
        arguments->completion->retain();
        OSAction *before;
        {
            Guard guard(ivars->locked);
            before = ivars->listener;
            ivars->listener = arguments->completion;
        }
        OSSafeReleaseNULL(before);
        return kIOReturnSuccess;
    }
    case WiredPadDriverMake:
        return structure ? make(structure) : kIOReturnBadArgument;
    case WiredPadDriverSend:
        return structure && arguments->scalarInputCount == 1 ? send(arguments->scalarInput[0], structure)
                                                             : kIOReturnBadArgument;
    case WiredPadDriverAnswer:
        return arguments->scalarInputCount == 1 ? answer(arguments->scalarInput[0], structure) : kIOReturnBadArgument;
    case WiredPadDriverLeave:
        // On macOS 10.15 a driver cannot end itself, and a newer one waits for the next start.
        return terminate ? terminate(ivars->provider, 0, nullptr) : kIOReturnUnsupported;
    default:
        return kIOReturnUnsupported;
    }
}

OSDictionary *WiredPadDeviceClient::description() { return ivars->description; }

/// What came out of a serialization lives in its bytes, which are the app's and go when its call ends.
/// These are the kinds of values that a device's properties have.
static OSDictionary *copied(OSDictionary *values) {
    OSDictionary *copies = OSDictionary::withCapacity(values->getCount());
    if (!copies) return nullptr;
    values->iterateObjects(^bool(OSObject *key, OSObject *value) {
        OSObject *copy = nullptr;
        if (OSData *data = OSDynamicCast(OSData, value)) {
            copy = OSData::withBytes(data->getBytesNoCopy(), data->getLength());
        } else if (OSNumber *number = OSDynamicCast(OSNumber, value)) {
            copy = OSNumber::withNumber(number->unsigned64BitValue(), 64);
        } else if (OSString *text = OSDynamicCast(OSString, value)) {
            copy = OSString::withCString(text->getCStringNoCopy(), text->getLength());
        }
        OSString *const name = OSDynamicCast(OSString, key);
        if (name && copy) copies->setObject(name->getCStringNoCopy(), copy);
        OSSafeReleaseNULL(copy);
        return false;
    });
    return copies;
}

kern_return_t WiredPadDeviceClient::make(OSData *description) {
    if (ivars->description) return kIOReturnExclusiveAccess;
    OSSerialization *serialized = OSSerialization::createFromBytes(
        description->getBytesNoCopy(), description->getLength(), ^(const void *, size_t) {});
    OSObject *object = serialized ? serialized->copyObject() : nullptr;
    if (OSDictionary *values = object ? OSDynamicCast(OSDictionary, object) : nullptr) {
        ivars->description = copied(values);
    }
    OSSafeReleaseNULL(object);
    OSSafeReleaseNULL(serialized);
    // Every cast here is of something: of nothing, it ends the driver on macOS 10.15.
    OSObject *const descriptor = ivars->description ? ivars->description->getObject(kIOHIDReportDescriptorKey) : nullptr;
    if (!descriptor || !OSDynamicCast(OSData, descriptor)) {
        os_log(OS_LOG_DEFAULT, "WiredPadDevices no description in %zu bytes", description->getLength());
        return kIOReturnBadArgument;
    }

    kern_return_t result = IOBufferMemoryDescriptor::Create(kIOMemoryDirectionInOut, longestReport, 0, &ivars->report);
    if (result != kIOReturnSuccess) return result;
    IOAddressSegment range = {};
    result = ivars->report->GetAddressRange(&range);
    if (result != kIOReturnSuccess) return result;
    ivars->reportBytes = reinterpret_cast<uint8_t *>(range.address);

    IOService *made = nullptr;
    result = Create(this, "Device", &made);
    if (result != kIOReturnSuccess) {
        os_log(OS_LOG_DEFAULT, "WiredPadDevices no device 0x%x", result);
        return result;
    }
    WiredPadDevice *device = OSDynamicCast(WiredPadDevice, made);
    if (!device) {
        made->release();
        return kIOReturnError;
    }
    Guard guard(ivars->locked);
    ivars->device = device;
    return kIOReturnSuccess;
}

/// macOS has read the bytes when this returns, so one buffer does for every report. The app's calls
/// come one after the other.
kern_return_t WiredPadDeviceClient::send(uint64_t timestamp, OSData *report) {
    const size_t length = report->getLength();
    if (!ivars->device) return kIOReturnNotReady;
    if (length == 0 || length > longestReport) return kIOReturnBadArgument;
    memcpy(ivars->reportBytes, report->getBytesNoCopy(), length);
    return ivars->device->handleReport(timestamp, ivars->report, uint32_t(length), kIOHIDReportTypeInput, 0);
}

kern_return_t WiredPadDeviceClient::ask(IOMemoryDescriptor *report, uint32_t reportID, OSAction *action) {
    uint64_t length = 0;
    report->GetLength(&length);
    IOUserClientAsyncArgumentsArray news = {};
    Question *free = nullptr;
    OSAction *listener;
    {
        Guard guard(ivars->locked);
        for (Question &question : ivars->questions) {
            if (!question.action) { free = &question; break; }
        }
        listener = ivars->listener;
        if (free && listener) {
            *free = { ++ivars->lastQuestion, report, action };
            report->retain();
            action->retain();
            listener->retain();
            news[2] = free->number;
        }
    }
    if (!free || !listener) return kIOReturnNotReady;
    news[0] = WiredPadDriverAsks;
    news[1] = reportID;
    news[3] = length;
    AsyncCompletion(listener, kIOReturnSuccess, news, newsCount);
    listener->release();
    return kIOReturnSuccess;
}

kern_return_t WiredPadDeviceClient::answer(uint64_t number, OSData *report) {
    Question found = {};
    WiredPadDevice *device;
    {
        Guard guard(ivars->locked);
        for (Question &question : ivars->questions) {
            if (!question.action || question.number != number) continue;
            found = question;
            question = {};
        }
        device = ivars->device;
        if (device) device->retain();
    }
    if (!found.action) {
        OSSafeReleaseNULL(device);
        return kIOReturnNotFound;
    }
    kern_return_t result = kIOReturnUnsupported;
    uint32_t length = 0;
    IOMemoryMap *map = nullptr;
    if (report && report->getLength() > 0 && found.report->CreateMapping(0, 0, 0, 0, 0, &map) == kIOReturnSuccess) {
        if (report->getLength() <= map->GetLength()) {
            length = uint32_t(report->getLength());
            memcpy(reinterpret_cast<void *>(map->GetAddress()), report->getBytesNoCopy(), length);
            result = kIOReturnSuccess;
        }
        map->release();
    }
    if (device) device->CompleteReport(found.action, result, length);
    found.action->release();
    found.report->release();
    OSSafeReleaseNULL(device);
    return kIOReturnSuccess;
}

void WiredPadDeviceClient::tell(IOMemoryDescriptor *report, uint32_t reportID) {
    IOUserClientAsyncArgumentsArray news = {};
    IOMemoryMap *map = nullptr;
    if (report->CreateMapping(kIOMemoryMapReadOnly, 0, 0, 0, 0, &map) != kIOReturnSuccess) return;
    const uint64_t length = map->GetLength();
    if (length <= (newsCount - newsBytesFrom) * sizeof(news[0])) {
        news[0] = WiredPadDriverTells;
        news[1] = reportID;
        news[2] = length;
        memcpy(&news[newsBytesFrom], reinterpret_cast<const void *>(map->GetAddress()), length);
    }
    map->release();
    if (!news[0]) return;
    OSAction *listener;
    {
        Guard guard(ivars->locked);
        listener = ivars->listener;
        if (listener) listener->retain();
    }
    if (!listener) return;
    AsyncCompletion(listener, kIOReturnSuccess, news, newsCount);
    listener->release();
}

// MARK: - A device

struct WiredPadDevice_IVars {
    WiredPadDeviceClient *client;
};

bool WiredPadDevice::init() {
    if (!super::init()) return false;
    ivars = IONewZero(WiredPadDevice_IVars, 1);
    return ivars != nullptr;
}

void WiredPadDevice::free() {
    if (ivars) {
        OSSafeReleaseNULL(ivars->client);
        IODelete(ivars, WiredPadDevice_IVars, 1);
    }
    super::free();
}

bool WiredPadDevice::handleStart(IOService *provider) {
    WiredPadDeviceClient *client = OSDynamicCast(WiredPadDeviceClient, provider);
    if (!client) return false;
    client->retain();
    ivars->client = client;
    return super::handleStart(provider);
}

OSDictionary *WiredPadDevice::newDeviceDescription() {
    OSDictionary *whole = ivars->client->description();
    OSDictionary *description = OSDictionary::withDictionary(whole, whole->getCount());
    if (!description) return nullptr;
    description->removeObject(kIOHIDReportDescriptorKey);
    // As macOS marks the devices an app makes: it offers them to drivers, its own among them.
    description->setObject("RegisterService", kOSBooleanTrue);
    description->setObject("HIDDefaultBehavior", kOSBooleanTrue);
    // Without it macOS asks the user to identify the keyboard.
    description->setObject("HIDVirtualDevice", kOSBooleanTrue);
    return description;
}

OSData *WiredPadDevice::newReportDescriptor() {
    OSData *descriptor = OSDynamicCast(OSData, ivars->client->description()->getObject(kIOHIDReportDescriptorKey));
    if (descriptor) descriptor->retain();
    return descriptor;
}

kern_return_t WiredPadDevice::getReport(IOMemoryDescriptor *report, IOHIDReportType reportType, IOOptionBits options,
                                        uint32_t, OSAction *action) {
    if (reportType != kIOHIDReportTypeFeature) return kIOReturnUnsupported;
    return ivars->client->ask(report, options & 0xFF, action);
}

kern_return_t WiredPadDevice::setReport(IOMemoryDescriptor *report, IOHIDReportType reportType, IOOptionBits options,
                                        uint32_t, OSAction *action) {
    uint64_t length = 0;
    report->GetLength(&length);
    if (reportType == kIOHIDReportTypeFeature) ivars->client->tell(report, options & 0xFF);
    // Lights of a keyboard and the like, which nothing shows, are taken all the same.
    CompleteReport(action, kIOReturnSuccess, uint32_t(length));
    return kIOReturnSuccess;
}
