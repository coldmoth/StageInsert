#include "StageInsertEngine.h"

#include <cerrno>
#include <charconv>
#include <cstdio>
#include <fcntl.h>
#include <fstream>
#include <memory>
#include <string>
#include <string_view>
#include <unistd.h>
#include <utility>
#include <vector>

namespace
{
bool writeProgress(const char* path, const char* state, size_t index)
{
    const auto marker = std::string(state) + " " + std::to_string(index) + "\n";
    const auto tempPath = std::string(path) + ".tmp";
    const int fd = open(tempPath.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd == -1)
        return false;

    size_t written = 0;
    while (written < marker.size())
    {
        const auto count = write(fd, marker.data() + written, marker.size() - written);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            break;
        written += static_cast<size_t>(count);
    }
    int synced;
    do
    {
        synced = fsync(fd);
    }
    while (synced < 0 && errno == EINTR);
    const int closed = close(fd);
    if (written != marker.size() || synced != 0 || closed != 0)
    {
        unlink(tempPath.c_str());
        return false;
    }
    if (rename(tempPath.c_str(), path) != 0)
    {
        unlink(tempPath.c_str());
        return false;
    }
    return true;
}
}

int main(int argc, char* argv[])
{
    size_t start = 0;
    if (argc != 5 || std::string_view(argv[1]) != "--scan-range")
    {
        std::fputs("Usage: StageInsertScanner --scan-range <manifest_path> <start_index> <progress_path>\n", stderr);
        return 2;
    }
    const std::string_view index(argv[3]);
    const auto end = index.data() + index.size();
    const auto parsed = std::from_chars(index.data(), end, start);
    if (parsed.ec != std::errc{} || parsed.ptr != end)
    {
        std::fputs("Invalid start index\n", stderr);
        return 2;
    }

    std::ifstream manifest(argv[2]);
    std::vector<std::pair<std::string, std::string>> entries;
    for (std::string line; std::getline(manifest, line);)
    {
        if (!line.empty() && line.back() == '\r')
            line.pop_back();
        const auto separator = line.find('\t');
        if (separator == std::string::npos || separator == 0 || separator + 1 == line.size()
            || line.find('\0') != std::string::npos)
        {
            std::fprintf(stderr, "Invalid manifest line %zu\n", entries.size() + 1);
            return 2;
        }
        entries.emplace_back(line.substr(0, separator), line.substr(separator + 1));
    }
    if (manifest.bad() || !manifest.eof())
    {
        std::fputs("Could not read scan manifest\n", stderr);
        return 2;
    }

    const std::unique_ptr<SIEngine, decltype(&si_engine_destroy)> engine(si_engine_create(), si_engine_destroy);
    if (!engine)
    {
        std::fputs("Could not create scanning engine\n", stderr);
        return 1;
    }
    si_engine_load_cached_plugins(engine.get());

    for (size_t idx = start; idx < entries.size(); ++idx)
    {
        const auto& [format, candidate] = entries[idx];
        if (!writeProgress(argv[4], "TRY", idx))
        {
            std::fputs("Could not persist TRY marker\n", stderr);
            return 1;
        }
        if (si_engine_scan_single_plugin(engine.get(), format.c_str(), candidate.c_str()) < 0)
        {
            writeProgress(argv[4], "ERR", idx);
            std::fputs("Could not scan or persist plugin cache\n", stderr);
            return 3;
        }
        if (!writeProgress(argv[4], "OK", idx))
        {
            std::fputs("Could not persist OK marker\n", stderr);
            return 1;
        }
        std::printf("PROGRESS %zu %zu %s\t%s\n", idx + 1, entries.size(), format.c_str(), candidate.c_str());
        std::fflush(stdout);
    }
    return 0;
}
