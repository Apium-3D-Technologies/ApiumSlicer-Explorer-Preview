#pragma once

#include <windows.h>
#include <objidl.h>

#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

struct ApiumMetadata {
    bool isApium = false;
    bool isZipContainer = false;

    std::wstring printer;
    std::wstring projectVersion;
    std::wstring materialType;
    std::wstring nozzleDiameter;
    std::wstring nozzleTemperature;
    std::wstring bedTemperature;
    std::wstring chamberTemperature;
    std::wstring layerHeight;
    std::wstring perimeters;
    std::wstring infillPattern;
    std::wstring infillDensity;
    std::wstring printTime;
    std::optional<double> filamentGrams;
    std::optional<double> filamentMeters;
    std::optional<std::size_t> printedPartCount;

    std::vector<uint8_t> thumbnailBytes;

#ifdef ASXP_DEBUG
    struct ParseDiagnostics {
        std::wstring container;
        std::wstring configPartStatus;
        std::wstring configPartPath;
        std::wstring decode;
        std::wstring apiumDetect;
        std::wstring missingFields;
    } diagnostics;
#endif
};

bool ReadStreamFully(IStream* stream, std::vector<uint8_t>& outBytes);
bool ReadFileFully(const wchar_t* filePath, std::vector<uint8_t>& outBytes);
// GCODE is read from the end in bounded windows. Full bytes are retained only
// for ZIP/mesh inputs that the preview renderer still needs.
bool ReadPreviewStream(IStream* stream, std::vector<uint8_t>& outBytes, ApiumMetadata& metadata, bool forceGcode = false);
bool ReadPreviewFile(const wchar_t* filePath, std::vector<uint8_t>& outBytes, ApiumMetadata& metadata);
bool IsZipContainer(const std::vector<uint8_t>& bytes);
bool LoadFallbackPng(HINSTANCE module, std::vector<uint8_t>& outBytes);
bool DecodePngToHBitmap(const std::vector<uint8_t>& pngBytes, UINT requestedMaxSize, HBITMAP* outBitmap);

ApiumMetadata ParseApiumMetadata(const std::vector<uint8_t>& fileBytes);
