# Shared by the actor build and the compile-only fixture checks.
# Arguments are a private object directory, output archive, then compiler flags.
build_actor_lib() (
  objects=$1 archive=$2
  shift 2
  for src in Sources/Actor/*.c Sources/Probe/MMShared.c Sources/Probe/MMRead.c Sources/Probe/MMWalk.c \
             Sources/Probe/MMFields.c Sources/Probe/MMActivity.c Sources/Probe/MMGit.c \
             Sources/Core/V2/MMRing.c Sources/Core/V2/MMState.c Sources/Core/V2/MMPulse.c; do
    clang "$@" -DMM_ACTOR_BUILD=1 -c "$src" -o "$objects/$(basename "$src").o" || exit 1
  done
  libtool -static -o "$archive" "$objects"/*.o
)
