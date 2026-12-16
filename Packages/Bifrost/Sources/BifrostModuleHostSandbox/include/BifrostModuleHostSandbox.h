// The calls of the module host that Swift can't make itself. The SDK declares sandbox_init in
// sandbox.h, which no Swift module exports, and marks it deprecated, which -warnings-as-errors
// would turn into a failed build, and a Mach lookup needs bootstrap_port, a global that Swift 6
// won't read as it isn't concurrency-safe, so this C wrapper makes both calls instead.
#ifndef BIFROST_MODULE_HOST_SANDBOX_H
#define BIFROST_MODULE_HOST_SANDBOX_H

// Puts the process in the sandbox of an SBPL profile for the rest of its life. It gives 0 when
// the sandbox is on and -1 when sandbox_init refused the profile.
int bifrost_enter_sandbox(const char *profile);

// Looks up a Mach service for the self-test and gives back bootstrap_look_up's kern_return_t, 0
// when the lookup worked. Any port it got is let go of before it returns, so the probe keeps
// nothing it was given.
int bifrost_probe_mach_lookup(const char *service);

#endif
