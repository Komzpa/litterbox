# Litterbox Qt client shell: network API object, card store model,
# page-loading hook and fallback inbox view. Page content under qt/pages
# is owned by another slice; this shell only loads it when present.
cmake_minimum_required(VERSION 3.20)
project(litterbox-qt VERSION 0.1 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

find_package(Qt6 6.5 REQUIRED COMPONENTS Core Gui Qml Quick Network Sql Test QuickControls2 Svg LinguistTools)
find_package(KF6Kirigami CONFIG REQUIRED)
if(NOT ANDROID)
    find_package(Qt6 6.5 REQUIRED COMPONENTS WebEngineQuick)
endif()

qt_standard_project_setup(REQUIRES 6.5)

enable_testing()
# Use -DLB_TEST_PLATFORM=xcb under an owned Xvfb for keyboard/focus tests.
set(LB_TEST_PLATFORM "offscreen" CACHE STRING "Qt platform used by CTest")

qt_add_executable(litterbox-qt
    src/main.cpp
    src/api.h
    src/api.cpp
    src/crashuploader.h
    src/crashuploader.cpp
    src/cardstoretransport.h
    src/a2astream.h
    src/a2astream.cpp
    src/androidupdater.h
    src/androidupdater.cpp
    src/CardStore.h
    src/CardStore.cpp
    src/timerules.h
    src/timerules.cpp
)
qt_add_translations(litterbox-qt
    TS_FILES i18n/screens_ru.ts i18n/screens_be.ts i18n/screens_en.ts src/qml/actions_ru.ts src/qml/actions_be.ts src/qml/actions_en.ts
    RESOURCE_PREFIX "/i18n"
)
# C++ updater strings (src/androidupdater.cpp) ship in the screens catalogs
# via the target's default lupdate sources; English catalogs carry source text.
if(NOT ANDROID)
    target_sources(litterbox-qt PRIVATE src/maildocumentprofile.h src/maildocumentprofile.cpp
        src/updatewatcher.h src/updatewatcher.cpp)
    target_link_libraries(litterbox-qt PRIVATE Qt6::WebEngineQuick)
else()
    target_sources(litterbox-qt PRIVATE src/androidmailview.h src/androidmailview.cpp)
endif()
target_compile_definitions(litterbox-qt PRIVATE LB_SOURCE_PAGES_DIR="${CMAKE_CURRENT_SOURCE_DIR}/pages")
set_property(TARGET litterbox-qt PROPERTY QT_ANDROID_PACKAGE_SOURCE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/android")
if(ANDROID)
    set_property(TARGET litterbox-qt PROPERTY QT_ANDROID_VERSION_CODE 52)
    set_property(TARGET litterbox-qt PROPERTY QT_ANDROID_VERSION_NAME "0.1-70")
    # Qt's Android TLS plugin loads OpenSSL at runtime; Android does not
    # supply it. Refuse an APK that can enroll over HTTP but never use HTTPS.
    foreach(_lb_openssl_name libcrypto_3.so libssl_3.so)
        set(_lb_openssl_found FALSE)
        foreach(_lb_extra_lib IN LISTS QT_ANDROID_EXTRA_LIBS)
            get_filename_component(_lb_extra_name "${_lb_extra_lib}" NAME)
            if(_lb_extra_name STREQUAL _lb_openssl_name AND EXISTS "${_lb_extra_lib}")
                set(_lb_openssl_found TRUE)
            endif()
        endforeach()
        if(NOT _lb_openssl_found)
            message(FATAL_ERROR "Android HTTPS requires ${_lb_openssl_name}; pass both OpenSSL 3 runtime paths in QT_ANDROID_EXTRA_LIBS")
        endif()
    endforeach()
    set_property(TARGET litterbox-qt PROPERTY QT_ANDROID_EXTRA_LIBS "${QT_ANDROID_EXTRA_LIBS}")
endif()

# Compiled-in default server URL. Android has no LB_SERVER environment, so
# the phone uses this until enrollment saves a server_url to QSettings.
# R17: the repo default stays empty (a LAN address is a deployment detail);
# release builds pass the real URL with -DLB_DEFAULT_SERVER_URL=<url>.
set(LB_DEFAULT_SERVER_URL "" CACHE STRING "Compiled-in default Litterbox server URL")
target_compile_definitions(litterbox-qt PRIVATE LB_DEFAULT_SERVER_URL="${LB_DEFAULT_SERVER_URL}")
set(LB_DEFAULT_LOCAL_SERVER_URL "" CACHE STRING "Compiled-in optional local LAN Litterbox server URL")
target_compile_definitions(litterbox-qt PRIVATE LB_DEFAULT_LOCAL_SERVER_URL="${LB_DEFAULT_LOCAL_SERVER_URL}")
set(LB_DEFAULT_LOCAL_SERVER_URL "" CACHE STRING "Compiled-in optional local LAN Litterbox server URL")
target_compile_definitions(litterbox-qt PRIVATE LB_DEFAULT_LOCAL_SERVER_URL="${LB_DEFAULT_LOCAL_SERVER_URL}")

# Page content under qt/pages is owned by the QML slice; the shell only loads
# it when present. Embed the same files as raw resources as well: on Android
# the compile-time LB_SOURCE_PAGES_DIR path does not exist, so the app falls
# back to this qrc prefix there. Raw resources, not QML_FILES, so page code
# stays owned by its slice (no type registration or lint of it here).
qt_add_resources(litterbox-qt "lb_pages"
    PREFIX "/qt/qml/litterbox/qml"
    FILES
        pages/EnrollmentPage.qml
        pages/SettingsPage.qml
        pages/GmailAccountsPage.qml
        pages/AgentThreadsPage.qml
        pages/AgentChatPage.qml
        pages/McpTokensPage.qml
        pages/MailDetailPage.qml
        pages/MailActionButton.qml
        pages/BackToInboxBar.qml
        pages/MailBodyAndroid.qml
        pages/MailBodyNative.qml
        pages/ReminderDialog.qml
)
if(NOT ANDROID)
    qt_add_resources(litterbox-qt "lb_mail_desktop"
        PREFIX "/qt/qml/litterbox/qml" FILES pages/MailBodyDesktop.qml)
endif()

# Bundled Breeze subset for named icons (desktop and Android). Android has no
# system Breeze theme, so the APK ships the SVGs it needs as a qrc icon theme
# named "litterbox" (see icons/litterbox/README and LICENSE.breeze).
file(GLOB_RECURSE _lb_icon_files RELATIVE "${CMAKE_CURRENT_SOURCE_DIR}" CONFIGURE_DEPENDS "icons/litterbox/*")
qt_add_resources(litterbox-qt "lb_icons"
    PREFIX "/"
    FILES ${_lb_icon_files}
)



set_source_files_properties(src/qml/CardActions.qml PROPERTIES QT_RESOURCE_ALIAS qml/CardActions.qml)

qt_add_qml_module(litterbox-qt
    URI litterbox
    VERSION 1.0
    QML_FILES
        qml/InboxView.qml
        qml/BundlePresentation.js
        src/qml/CardActions.qml
)

set(LB_KIRIGAMI_QML_IMPORT_PATH "" CACHE PATH "Kirigami QML import root for Android deployment")
if(NOT LB_KIRIGAMI_QML_IMPORT_PATH AND KF6Kirigami_DIR)
    # Android builds install Kirigami into a standalone prefix whose QML tree
    # sits outside Qt's own import path. Without it the QML import scanner
    # leaves org.kde.kirigami unresolved (no PATH/PLUGIN) and the APK omits
    # the Kirigami QML plugin. Derive the root from the Kirigami package
    # location unless the caller passes -DLB_KIRIGAMI_QML_IMPORT_PATH.
    get_filename_component(_lb_kirigami_qml_root "${KF6Kirigami_DIR}/../../qml" ABSOLUTE)
    if(EXISTS "${_lb_kirigami_qml_root}/org/kde/kirigami/qmldir")
        set(LB_KIRIGAMI_QML_IMPORT_PATH "${_lb_kirigami_qml_root}")
    endif()
endif()
if(LB_KIRIGAMI_QML_IMPORT_PATH)
    set_property(TARGET litterbox-qt PROPERTY QT_QML_IMPORT_PATH "${LB_KIRIGAMI_QML_IMPORT_PATH}")
endif()
target_link_libraries(litterbox-qt PRIVATE
    Qt6::Core
    Qt6::Gui
    Qt6::Qml
    Qt6::Quick
    Qt6::Network
    Qt6::Sql
    Qt6::QuickControls2
    Qt6::Svg
    KF6::Kirigami
)

# Reuse the canonical CardStore's isolated QtTest target.
add_subdirectory(tests)

qt_add_executable(tst_timerules tests/tst_timerules.cpp src/timerules.h src/timerules.cpp)
target_include_directories(tst_timerules PRIVATE src)
target_link_libraries(tst_timerules PRIVATE Qt6::Core Qt6::Test)
add_test(NAME timerules COMMAND tst_timerules)
qt_add_executable(tst_i18n tests/tst_i18n.cpp)
target_link_libraries(tst_i18n PRIVATE Qt6::Core Qt6::Test)
target_compile_definitions(tst_i18n PRIVATE LB_QT_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}")
add_test(NAME i18n COMMAND tst_i18n)
find_package(Python3 COMPONENTS Interpreter REQUIRED)
add_test(NAME icon_oracle COMMAND Python3::Interpreter ${CMAKE_CURRENT_SOURCE_DIR}/tests/icon_oracle.py ${CMAKE_CURRENT_SOURCE_DIR})

qt_add_executable(tst_api tests/tst_api.cpp src/api.h src/api.cpp)
target_include_directories(tst_api PRIVATE src)
target_link_libraries(tst_api PRIVATE Qt6::Core Qt6::Qml Qt6::Network Qt6::Test)
add_test(NAME api COMMAND tst_api)

qt_add_executable(tst_crashuploader tests/tst_crashuploader.cpp src/crashuploader.h src/crashuploader.cpp src/api.h src/api.cpp)
target_include_directories(tst_crashuploader PRIVATE src)
target_link_libraries(tst_crashuploader PRIVATE Qt6::Core Qt6::Qml Qt6::Network Qt6::Test)
add_test(NAME crashuploader COMMAND tst_crashuploader)
if(NOT ANDROID)
    find_package(Java COMPONENTS Development QUIET)
    if(Java_FOUND)
        add_test(NAME crashstore COMMAND ${CMAKE_COMMAND}
            -DJAVAC=${Java_JAVAC_EXECUTABLE} -DJAVA=${Java_JAVA_EXECUTABLE}
            -DSOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR} -DOUTPUT_DIR=${CMAKE_CURRENT_BINARY_DIR}/crashstore-oracle
            -P ${CMAKE_CURRENT_SOURCE_DIR}/tests/crashstore_oracle.cmake)
    endif()
endif()

qt_add_executable(tst_a2astream tests/tst_a2astream.cpp src/a2astream.h src/a2astream.cpp src/api.h src/api.cpp)
target_include_directories(tst_a2astream PRIVATE src)
target_link_libraries(tst_a2astream PRIVATE Qt6::Core Qt6::Qml Qt6::Network Qt6::Test)
add_test(NAME a2astream COMMAND tst_a2astream)
qt_add_executable(tst_androidupdater tests/tst_androidupdater.cpp src/androidupdater.h src/androidupdater.cpp)
target_include_directories(tst_androidupdater PRIVATE src)
target_link_libraries(tst_androidupdater PRIVATE Qt6::Core Qt6::Network Qt6::Test)
qt_add_executable(tst_serverurl tests/tst_serverurl.cpp src/api.h src/api.cpp)
target_include_directories(tst_serverurl PRIVATE src)
target_link_libraries(tst_serverurl PRIVATE Qt6::Core Qt6::Qml Qt6::Network Qt6::Test)
qt_add_executable(tst_updatewatcher tests/tst_updatewatcher.cpp src/updatewatcher.h src/updatewatcher.cpp)
target_include_directories(tst_updatewatcher PRIVATE src)
target_link_libraries(tst_updatewatcher PRIVATE Qt6::Core Qt6::Test)
if(NOT ANDROID)
    find_program(XVFB_RUN NAMES xvfb-run)
    find_program(SYSTEMD_RUN NAMES systemd-run)
    if(XVFB_RUN AND SYSTEMD_RUN)
        add_test(NAME restart_service_survival
            COMMAND ${XVFB_RUN} -a ${CMAKE_CURRENT_SOURCE_DIR}/tests/restart_service_survival.sh
                    $<TARGET_FILE:litterbox-qt> ${CMAKE_CURRENT_BINARY_DIR}/restart-service-survival)
        set_tests_properties(restart_service_survival PROPERTIES TIMEOUT 60 SKIP_RETURN_CODE 77)
    endif()
endif()
add_test(NAME serverurl COMMAND tst_serverurl)
add_test(NAME updatewatcher COMMAND tst_updatewatcher)
add_test(NAME androidupdater COMMAND tst_androidupdater)


# Page slice QMLTestUnit specs (owned by the screens slice), run headless.
file(GLOB _lb_page_tests "${CMAKE_CURRENT_SOURCE_DIR}/tests/tst_*.qml")
list(REMOVE_ITEM _lb_page_tests
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/tst_touchdefects.qml"
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/tst_inboxlayout.qml"
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/tst_journaldelete.qml"
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/tst_androidinboxpolish.qml"
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/tst_bundleexpand.qml"
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/tst_scrollresilience.qml"
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/tst_senderphotopaint.qml"
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/tst_mailopen.qml"
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/tst_maildetail.qml")
find_program(QMLTESTRUNNER6 NAMES qmltestrunner PATHS "/usr/lib/qt6/bin" NO_DEFAULT_PATH)
if (QMLTESTRUNNER6)
    foreach (_test ${_lb_page_tests})
        get_filename_component(_test_name ${_test} NAME_WE)
        add_test(NAME ${_test_name}
                 COMMAND ${QMLTESTRUNNER6} -input ${_test}
                         -import ${CMAKE_CURRENT_SOURCE_DIR}/tests/qml-imports -platform ${LB_TEST_PLATFORM})
        set_tests_properties(${_test_name} PROPERTIES WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR})
    endforeach()
    add_test(NAME tst_touchdefects
             COMMAND ${QMLTESTRUNNER6} -input ${CMAKE_CURRENT_SOURCE_DIR}/tests/tst_touchdefects.qml
                     -import ${CMAKE_CURRENT_SOURCE_DIR}/tests/qml-imports -platform ${LB_TEST_PLATFORM})
    set_tests_properties(tst_touchdefects PROPERTIES WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR})
    if(ANDROID)
        add_test(NAME tst_mailopen
                 COMMAND ${QMLTESTRUNNER6} -input ${CMAKE_CURRENT_SOURCE_DIR}/tests/tst_mailopen.qml
                         -import ${CMAKE_CURRENT_SOURCE_DIR}/tests/qml-imports -platform ${LB_TEST_PLATFORM})
        set_tests_properties(tst_mailopen PROPERTIES WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR})
    endif()
endif()
# The mail body renders in QtWebEngine on desktop, which must be initialized
# before the GUI application exists; qmltestrunner cannot do that.
if(NOT ANDROID)
    find_package(Qt6 REQUIRED COMPONENTS QuickTest)
    qt_add_executable(tst_maildetail tests/maildetail_runner.cpp src/maildocumentprofile.h src/maildocumentprofile.cpp)
    # Exercise the APK's bundled theme, not the proof host's installed icons.
    qt_add_resources(tst_maildetail "lb_test_icons" PREFIX "/" FILES ${_lb_icon_files})
    target_include_directories(tst_maildetail PRIVATE src)
    target_compile_definitions(tst_maildetail PRIVATE LB_BUNDLED_ICON_PROOF LB_MAIL_FIXTURES_DIR="${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures")
    target_link_libraries(tst_maildetail PRIVATE Qt6::Quick Qt6::QuickTest Qt6::WebEngineQuick)
    add_test(NAME tst_maildetail
             COMMAND tst_maildetail -input ${CMAKE_CURRENT_SOURCE_DIR}/tests/tst_maildetail.qml
                     -import ${CMAKE_CURRENT_SOURCE_DIR}/tests/qml-imports)
    set_tests_properties(tst_maildetail PROPERTIES WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}
                         # The installed Plasma session resolves controls through
                         # org.kde.desktop; the default Basic style hides the dark
                         # button fill reported on the 0.1-7 build.
                         ENVIRONMENT "QT_QPA_PLATFORM=${LB_TEST_PLATFORM};QT_QUICK_CONTROLS_STYLE=org.kde.desktop")
    add_test(NAME tst_mailopen
             COMMAND tst_maildetail -input ${CMAKE_CURRENT_SOURCE_DIR}/tests/tst_mailopen.qml
                     -import ${CMAKE_CURRENT_SOURCE_DIR}/tests/qml-imports)
    set_tests_properties(tst_mailopen PROPERTIES WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}
                         ENVIRONMENT "QT_QPA_PLATFORM=${LB_TEST_PLATFORM};QT_QUICK_CONTROLS_STYLE=org.kde.desktop")
    # These visual consumers share the owned screenshot-directory prerequisite.
    foreach(_test_name tst_inboxlayout tst_androidinboxpolish)
        add_test(NAME ${_test_name}
                 COMMAND tst_maildetail -input ${CMAKE_CURRENT_SOURCE_DIR}/tests/${_test_name}.qml
                         -import ${CMAKE_CURRENT_SOURCE_DIR}/tests/qml-imports)
        set_tests_properties(${_test_name} PROPERTIES WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}
                             ENVIRONMENT "QT_QPA_PLATFORM=${LB_TEST_PLATFORM};QT_QUICK_CONTROLS_STYLE=org.kde.desktop")
    endforeach()
endif()

# Install desktop executables to bin and Android module libraries to lib.
install(TARGETS litterbox-qt RUNTIME DESTINATION bin LIBRARY DESTINATION lib)
install(FILES debian/litterbox-qt.desktop DESTINATION share/applications)
install(FILES debian/litterbox-qt.svg DESTINATION share/icons/hicolor/scalable/apps)
