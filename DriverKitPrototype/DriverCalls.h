#ifndef WiredPadDriverCalls_h
#define WiredPadDriverCalls_h

/// What the Mac app and the driver say to each other over one connection, which is one input device.
enum {
    /// Asynchronous, and first: the driver answers it again and again, with a `WiredPadDriverNews`.
    WiredPadDriverListen = 0,
    /// Makes the device. Structure: its properties, as IOCFSerialize writes them in binary.
    WiredPadDriverMake = 1,
    /// Sends an input report. Scalar: its time. Structure: the report, led by its ID.
    WiredPadDriverSend = 2,
    /// Scalar: the question. Structure: the feature report asked for, or none.
    WiredPadDriverAnswer = 3,
    /// Ends the driver. macOS starts a newer version only once this one has ended.
    WiredPadDriverLeave = 4
};

/// The driver's version, which its service in the registry carries under this name.
#define WiredPadDriverVersionKey "WiredPadDriverVersion"

/// The first of the 16 numbers that come with news; a report ID, then
/// - for a question: its number and the most bytes the answer may have;
/// - for a change: the report's length and, from the fifth number on, its bytes.
enum {
    WiredPadDriverAsks = 1,
    WiredPadDriverTells = 2
};

#endif
