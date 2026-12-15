#import <Foundation/Foundation.h>
#import <IOBluetooth/IOBluetooth.h>

#include "SonyWearBridge.h"
#include <mdr-bt/ConnectionMacOS.h>
#include <mdr-c/Headphones.h>

#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>

using namespace std::chrono_literals;

struct SonyWearSession {
    std::string address;
    std::string deviceName;
    SonyWearCallback callback;
    void* context;
    std::mutex mutex;
    std::condition_variable cv;
    bool stopRequested = false;
    std::thread worker;

    SonyWearSession(std::string addr, std::string name, SonyWearCallback cb, void* ctx)
        : address(std::move(addr)), deviceName(std::move(name)), callback(cb), context(ctx) {
        worker = std::thread([this] { run(); });
    }

    ~SonyWearSession() {
        {
            std::scoped_lock lock(mutex);
            stopRequested = true;
        }
        cv.notify_all();
        if (worker.joinable()) worker.join();
    }

    bool shouldStop() {
        std::scoped_lock lock(mutex);
        return stopRequested;
    }

    bool waitFor(std::chrono::milliseconds delay) {
        std::unique_lock lock(mutex);
        return !cv.wait_for(lock, delay, [this] { return stopRequested; });
    }

    std::string resolveAddress() {
        if (!address.empty()) return address;
        @autoreleasepool {
            for (IOBluetoothDevice* dev in [IOBluetoothDevice pairedDevices]) {
                if (!dev.isConnected) continue;
                NSString* devName = dev.name ?: @"";
                if (!deviceName.empty() && [devName caseInsensitiveCompare:@(deviceName.c_str())] == NSOrderedSame) {
                    NSString* norm = [dev.addressString stringByReplacingOccurrencesOfString:@"-" withString:@":"];
                    if (norm.length > 0) return norm.uppercaseString.UTF8String;
                }
            }
        }
        return {};
    }

    bool connect(MDRConnection* conn, const std::string& addr, MDRHeadphones** outHeadphones) {
        for (const char* uuid : {MDR_SERVICE_UUID_V2, MDR_SERVICE_UUID_V1}) {
            if (shouldStop()) return false;
            MDRResult r = mdrConnectionConnect(conn, addr.c_str(), uuid);
            const auto deadline = std::chrono::steady_clock::now() + 10s;
            while ((r == MDR_RESULT_INPROGRESS || r == MDR_RESULT_ERROR_TIMEOUT) && !shouldStop()) {
                if (std::chrono::steady_clock::now() > deadline) break;
                r = mdrConnectionPoll(conn, 100);
            }
            if (shouldStop()) {
                mdrConnectionDisconnect(conn);
                return false;
            }
            if (r == MDR_RESULT_OK) {
                const MDRProtocolVersion proto =
                    std::strcmp(uuid, MDR_SERVICE_UUID_V1) == 0 ? MDR_PROTOCOL_V1 : MDR_PROTOCOL_V2;
                MDRHeadphones* h = nullptr;
                // INIT_LOG subscribes to unitWear/unitRemove notifications; read-only (never calls RequestCommit).
                const MDRHeadphonesInitFlags flags =
                    MDR_HEADPHONES_INIT_DISCOVERY | MDR_HEADPHONES_INIT_WEARING_STATUS | MDR_HEADPHONES_INIT_LOG;
                if (mdrHeadphonesCreate(MDR_ABI_VERSION, conn, proto, &h) == MDR_RESULT_OK &&
                    mdrHeadphonesRequestInit(h, flags) == MDR_RESULT_OK) {
                    *outHeadphones = h;
                    return true;
                }
                if (h) mdrHeadphonesDestroy(h);
            }
            mdrConnectionDisconnect(conn);
        }
        return false;
    }

    void emitWearingStatus(MDRHeadphones* h) {
        if (!callback || shouldStop()) return;
        MDRWearingStatus ws = MDR_WEARING_STATUS_UNKNOWN;
        if (mdrHeadphonesGetWearingStatus(h, &ws) == MDR_RESULT_OK && ws != MDR_WEARING_STATUS_UNKNOWN) {
            callback(context, static_cast<uint32_t>(ws));
        }
    }

    void session(MDRHeadphones* h) {
        MDRHeadphonesSyncFlags pendingSync = MDR_HEADPHONES_SYNC_NONE;
        while (!shouldStop()) {
            MDREvent ev = MDR_EVENT_NONE;
            if (mdrHeadphonesPoll(h, &ev) != MDR_RESULT_OK) return;

            switch (ev) {
            case MDR_EVENT_INITIALIZE_COMPLETE: {
                MDRWearingStatus ws = MDR_WEARING_STATUS_UNKNOWN;
                if (mdrHeadphonesGetWearingStatus(h, &ws) == MDR_RESULT_OK && ws != MDR_WEARING_STATUS_UNKNOWN) {
                    if (callback && !shouldStop()) callback(context, static_cast<uint32_t>(ws));
                } else {
                    pendingSync |= MDR_HEADPHONES_SYNC_WEARING_STATUS;
                }
                break;
            }
            case MDR_EVENT_WEARING_STATUS_CHANGED:
                emitWearingStatus(h);
                break;
            case MDR_EVENT_NEED_SYNC: {
                MDRHeadphonesSyncFlags flags = MDR_HEADPHONES_SYNC_NONE;
                if (mdrHeadphonesGetSync(h, &flags) == MDR_RESULT_OK) {
                    pendingSync |= (flags & MDR_HEADPHONES_SYNC_WEARING_STATUS);
                }
                break;
            }
            default:
                break;
            }

            if (pendingSync != MDR_HEADPHONES_SYNC_NONE && mdrHeadphonesIsReady(h)) {
                if (mdrHeadphonesRequestSync(h, pendingSync) != MDR_RESULT_OK) return;
                pendingSync = MDR_HEADPHONES_SYNC_NONE;
            }

            if (ev == MDR_EVENT_NONE) {
                if (!waitFor(100ms)) return;
            }
        }
    }

    void run() {
        MDRConnectionMacOS* backend = mdrConnectionMacOSCreate();
        MDRConnection* conn = mdrConnectionMacOSGet(backend);
        auto backoff = 5s;

        while (!shouldStop()) {
            const std::string addr = resolveAddress();
            if (addr.empty()) {
                if (!waitFor(backoff)) break;
                backoff = std::min(backoff * 2, 30s);
                continue;
            }

            MDRHeadphones* h = nullptr;
            if (connect(conn, addr, &h)) {
                backoff = 5s;
                session(h);
                mdrHeadphonesDestroy(h);
                mdrConnectionDisconnect(conn);
                if (!shouldStop() && !waitFor(5s)) break;
            } else {
                if (!waitFor(backoff)) break;
                backoff = std::min(backoff * 2, 30s);
            }
        }

        mdrConnectionDisconnect(conn);
        mdrConnectionMacOSDestroy(backend);
    }
};

SonyWearSession* sony_wear_start(const char* address, const char* deviceName, SonyWearCallback callback, void* context) {
    return new SonyWearSession(address ? address : "", deviceName ? deviceName : "", callback, context);
}

void sony_wear_stop(SonyWearSession* session) {
    delete session;
}
