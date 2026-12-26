#pragma once
#include <algorithm>
#include <cerrno>
#include <cstdint>
#include <unistd.h>
#include <vector>

namespace ichor {
// Accept whole input events, including both delimiters of a bracketed paste.
// Advancing a read cursor avoids shifting a long paste after every short write.
class InputQueue {
    static constexpr size_t limit = 4u << 20;
    std::vector<uint8_t> bytes;
    size_t head = 0;
public:
    size_t pending() const { return bytes.size() - head; }

    bool append(const void *data, size_t n) {
        if (!n) return true;
        if (!data || n > limit - pending()) return false;
        if (head && (head >= pending() || n > limit - bytes.size())) {
            bytes.erase(bytes.begin(), bytes.begin() + head);
            head = 0;
        }
        auto p = static_cast<const uint8_t *>(data);
        bytes.insert(bytes.end(), p, p + n);
        return true;
    }

    // fd must be nonblocking. Leave remaining bytes for the next write event.
    bool flush(int fd) {
        for (int i = 0; i < 8 && pending(); ++i) {
            ssize_t sent = write(fd, bytes.data() + head, std::min<size_t>(pending(), 16384));
            if (sent < 0 && errno == EINTR) continue;
            if (sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return true;
            if (sent <= 0) return false;
            head += size_t(sent);
        }
        if (!pending()) { bytes.clear(); head = 0; }
        return true;
    }
};
}
