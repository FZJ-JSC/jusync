# The nine ANARI example programs that ship in /usr/local/bin, built against
# the ANARI SDK alone (no device sources needed).

cmake_minimum_required(VERSION 3.18)
project(anari_usd_examples LANGUAGES C CXX)

include(GNUInstallDirs)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Provides anari::anari from the SDK installed in /usr/local.
find_package(anari REQUIRED)

# The examples call stbi_load; this is the same vendored copy the device uses.
add_subdirectory(thirdparty/stb_image)

add_subdirectory(examples)
