idf_component_register(
    SRCS "app_main.c"
    INCLUDE_DIRS "." "${CMAKE_CURRENT_BINARY_DIR}"
    REQUIRES driver esp_lcd esp_timer freertos esp_hw_support
)

if(NOT CMAKE_BUILD_EARLY_EXPANSION)
    get_filename_component(KERN_ROOT "${CMAKE_CURRENT_LIST_DIR}/../../../.." ABSOLUTE)
    set(KERN_BIN "${KERN_ROOT}/build/kern")
    if(DEFINED ENV{KERNC} AND NOT "$ENV{KERNC}" STREQUAL "")
        set(KERN_BIN "$ENV{KERNC}")
    endif()

    set(KN_SRC "${CMAKE_CURRENT_LIST_DIR}/../tdisplay_ui.kn")
    set(KN_GEN_C "${CMAKE_CURRENT_BINARY_DIR}/tdisplay_ui_kn.c")

    add_custom_command(
        OUTPUT "${KN_GEN_C}"
        COMMAND "${KERN_BIN}" build --emit-c "${KN_SRC}" -o "${KN_GEN_C}"
        DEPENDS
            "${KN_SRC}"
            "${KERN_ROOT}/std/ui.kn"
            "${KERN_ROOT}/std/ui_sw.kn"
            "${KERN_ROOT}/std/str.kn"
            "${KERN_ROOT}/std/result.kn"
        COMMENT "Compiling Kernite UI (tdisplay_ui.kn -> tdisplay_ui_kn.c)"
        VERBATIM
    )
    add_custom_target(kernite_tdisplay_gen DEPENDS "${KN_GEN_C}")
    add_dependencies(${COMPONENT_LIB} kernite_tdisplay_gen)
    target_compile_options(${COMPONENT_LIB} PRIVATE -Wall -Wextra -Werror)
endif()
