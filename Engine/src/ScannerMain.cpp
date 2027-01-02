#include "StageInsertEngine.h"

#include <cerrno>
#include <charconv>
#include <csignal>
#include <cstdio>
#include <exception>
#include <fcntl.h>
#include <fstream>
#include <memory>
#include <string>
#include <string_view>
#if defined(_WIN32)
#include <io.h>
#include <process.h>
#include <sys/stat.h>
#include <windows.h>
#else
#include <sys/resource.h>
#include <unistd.h>
#endif
#include <utility>
#include <vector>

namespace
{
#if !defined(_WIN32)
alignas(16) unsigned char gAltSignalStack[65536];
#endif

void crashSignalHandler(int sig)
{
    _exit(128 + (sig & 0x7f));
}

void installCrashGuards()
{
#if defined(_WIN32)
    SetErrorMode(GetErrorMode() | SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX);
    constexpr int kCrashSignals[] = {SIGSEGV, SIGABRT, SIGILL, SIGFPE};
    for (int sig : kCrashSignals)
        std::signal(sig, crashSignalHandler);
#else
    rlimit coreLimit{0, 0};
    setrlimit(RLIMIT_CORE, &coreLimit);

    stack_t altStack{};
    altStack.ss_sp = gAltSignalStack;
    altStack.ss_size = sizeof(gAltSignalStack);
    altStack.ss_flags = 0;
    sigaltstack(&altStack, nullptr);

    struct sigaction sa{};
    sa.sa_handler = crashSignalHandler;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = SA_ONSTACK | SA_NODEFER;

    constexpr int kCrashSignals[] = {SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGFPE, SIGTRAP};
    for (int sig : kCrashSignals)
        sigaction(sig, &sa, nullptr);
#endif

    std::set_terminate([]() { _exit(128 + SIGABRT); });
}

bool writeProgress(const char* path, const char* state, size_t index)
{
    const auto marker = std::string(state) + " " + std::to_string(index) + "\n";
    const auto tempPath = std::string(path) + ".tmp";
#if defined(_WIN32)
    const int fd = _open(tempPath.c_str(), _O_WRONLY | _O_CREAT | _O_TRUNC | _O_BINARY, _S_IREAD | _S_IWRITE);
#else
    const int fd = open(tempPath.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
#endif
    if (fd == -1)
        return false;

    size_t written = 0;
    while (written < marker.size())
    {
#if defined(_WIN32)
        const auto count = _write(fd, marker.data() + written, static_cast<unsigned>(marker.size() - written));
#else
        const auto count = write(fd, marker.data() + written, marker.size() - written);
#endif
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            break;
        written += static_cast<size_t>(count);
    }
    int synced;
    do
    {
#if defined(_WIN32)
        synced = _commit(fd);
#else
        synced = fsync(fd);
#endif
    }
    while (synced < 0 && errno == EINTR);
#if defined(_WIN32)
    const int closed = _close(fd);
#else
    const int closed = close(fd);
#endif
    if (written != marker.size() || synced != 0 || closed != 0)
    {
        std::remove(tempPath.c_str());
        return false;
    }
#if defined(_WIN32)
    if (!MoveFileExA(tempPath.c_str(), path, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
#else
    if (std::rename(tempPath.c_str(), path) != 0)
#endif
    {
        std::remove(tempPath.c_str());
        return false;
    }
    return true;
}
}

int main(int argc, char* argv[])
{
    installCrashGuards();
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
        installCrashGuards();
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
