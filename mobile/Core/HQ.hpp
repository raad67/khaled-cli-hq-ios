// Mobile port of Khaled CLI HQ and tiktok_quality. See Licenses/.
#pragma once
#include <cstdint>
#include <functional>
#include <string>
#include <vector>
namespace hq {
constexpr uint32_t MaxFrames = 1000000;
struct Plan {
    int num = 30, den = 1, step = 1;
    bool variable = false;
    std::vector<uint32_t> source;   // indexed by output frame, in presentation order
    double fps() const { return double(num)/den; }
};
Plan plan(std::vector<double> pts, double duration);
struct Dimensions { int width, height; };
Dimensions fit(double width, double height, int shortSide);
int bitRate(int shortSide, double fps);
struct Stats {
    uint32_t frames, declared, audioSamples;
    uint64_t bytes;
    double duration;
};
// 0...1. Returning false cancels. Destination must be a new file.
using Progress = std::function<bool(double)>;
Stats transform(const std::string &prepared, const std::string &output, const Progress &progress = {});
// Independent read-back. Checks the sample tables and every media byte.
Stats verify(const std::string &prepared, const std::string &output, const Progress &progress = {});
double psnr(const uint8_t* a, const uint8_t* b, size_t n);
}
