if(NOT QMLFORMAT_PROGRAM)
    message(FATAL_ERROR "QMLFORMAT_PROGRAM not specified")
endif()
if(NOT SOURCE_DIR)
    message(FATAL_ERROR "SOURCE_DIR not specified")
endif()

file(GLOB_RECURSE QML_FILES "${SOURCE_DIR}/qml/*.qml")
list(SORT QML_FILES)

set(FAILED_FILES)
foreach(QML_FILE IN LISTS QML_FILES)
    execute_process(
        COMMAND "${QMLFORMAT_PROGRAM}" "${QML_FILE}"
        WORKING_DIRECTORY "${SOURCE_DIR}"
        OUTPUT_VARIABLE FORMATTED
        RESULT_VARIABLE RC
    )
    if(NOT RC EQUAL 0)
        message(FATAL_ERROR "qmlformat failed on ${QML_FILE}")
    endif()
    file(READ "${QML_FILE}" ORIGINAL)
    if(NOT ORIGINAL STREQUAL FORMATTED)
        list(APPEND FAILED_FILES "${QML_FILE}")
    endif()
endforeach()

if(FAILED_FILES)
    message(FATAL_ERROR "QML formatting drift detected in:\n  ${FAILED_FILES}\nRun: find qml -name '*.qml' -print0 | xargs -0 qmlformat -i")
endif()
