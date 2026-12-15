#include "vendor/iss/include/ISS.h"
#include "vendor/iss/event_serialize.h"
#include <CoreFoundation/CoreFoundation.h>

// SkyLight (private)
int CGSMainConnectionID(void);
uint64_t CGSGetActiveSpace(int cid);
CFArrayRef CGSCopyManagedDisplaySpaces(int cid, CFStringRef display) CF_RETURNS_RETAINED;
CFArrayRef CGSCopySpacesForWindows(int cid, int mask, CFArrayRef windowIDs) CF_RETURNS_RETAINED;

// MultitouchSupport (private). Layout is 96 bytes, stable since 10.6.
typedef struct { float x, y; } MTPoint;
typedef struct { MTPoint pos, vel; } MTVector;
typedef struct {
    int frame;
    double timestamp;
    int identifier, state, fingerId, handId;
    MTVector normalized;
    float zTotal;
    int unused1;
    float angle, majorAxis, minorAxis;
    MTVector absolute;
    int unused2, unused3;
    float zDensity;
} MTTouch;
typedef void *MTDeviceRef;
typedef int (*MTContactCallbackFunction)(MTDeviceRef, MTTouch *, int, double, int);
CFArrayRef MTDeviceCreateList(void) CF_RETURNS_RETAINED;
void MTRegisterContactFrameCallback(MTDeviceRef, MTContactCallbackFunction);
void MTDeviceStart(MTDeviceRef, int);
