#!/bin/zsh
# Builds Pet for judging: as fast as the real app, but with its development options.
#
#     Tools/judge/build.sh
#
# The app ends up in build/judge, which git ignores. Prints the errors, if there are any.
cd "$(dirname "$0")/../.." || exit 1
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
mkdir -p build
xcodebuild -project Pet.xcodeproj -scheme Pet -configuration Debug -derivedDataPath build/judge CODE_SIGNING_ALLOWED=NO \
    SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=singlefile build > build/judge.log 2>&1
code=$?
grep -E "error:" build/judge.log | grep -v scntool | sort -u | head -25
[[ $code == 0 ]] && echo "built" || echo "BUILD FAILED, see build/judge.log"
exit $code
