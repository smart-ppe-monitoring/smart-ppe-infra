@echo off
chcp 65001 > nul
title Smart PPE Monitoring - Chạy Kiểm Thử Toàn Diện (smart-ppe-infra)

echo ==============================================================================
echo  🧪 SMART PPE MONITORING - CHẠY BỘ KIỂM THỬ TOÀN DIỆN (E2E TEST)
echo ==============================================================================
echo.

echo [0/1] Đang kiểm tra đồng bộ hợp đồng dùng chung (@smart-ppe/common)...
if exist "..\smart-ppe-shared-contracts\scripts\sync-common.mjs" (
    node ..\smart-ppe-shared-contracts\scripts\sync-common.mjs --check
    if %ERRORLEVEL% neq 0 (
        echo.
        echo ❌ LỖI ĐỒNG BỘ HỢP ĐỒNG DÙNG CHUNG! Chạy 'pnpm run sync:common' trong smart-ppe-shared-contracts.
        exit /b %ERRORLEVEL%
    )
)

echo [1/1] Đang thực thi kiểm thử tích hợp toàn bộ API qua Gateway & Microservices...
call npx -y tsx scripts/tests/test_all_apis_comprehensive.ts
set TEST_EXIT_CODE=%ERRORLEVEL%
if %TEST_EXIT_CODE% neq 0 (
    echo.
    echo ❌ KIỂM THỬ THẤT BẠI với mã lỗi %TEST_EXIT_CODE%!
    exit /b %TEST_EXIT_CODE%
)

pause
