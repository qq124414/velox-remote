#include "service/VeloxService.h"

int wmain(int argc, wchar_t* argv[]) {
    return velox::service::VeloxService::RunCommandLine(argc, argv);
}
