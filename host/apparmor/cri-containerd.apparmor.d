# containerd's profile for every container, as contrib/apparmor/template.go at tag v2.3.7-k3s1 (the containerd that
# K3S_VERSION's go.mod names in its replace line) renders it on this host: abi/3.0, daemon profile unconfined, no
# rootlesskit. Two rules are added that containerd's release/2.3 has: since Ubuntu's kernel 7.0.0-41 a container process
# runs as cri-containerd.apparmor.d//&unconfined, and without them Postgres cannot signal its own processes
# (containerd/containerd#14485). Delete the copy once k3s ships a containerd whose template holds them:
# tests/apparmor/containerd_template_lacks_the_stacked_peer_rules_while_the_copy_is_declared.sh turns red then, and
# docs/runbooks/remove-a-host-part.md names the removal. containerd loads its own profile only when none of this name is
# loaded, so the bootstrap's reload keeps this one.
abi <abi/3.0>,


#include <tunables/global>


profile cri-containerd.apparmor.d flags=(attach_disconnected,mediate_deleted) {

  #include <abstractions/base>


  network,
  capability,
  file,
  umount,
  # Host (privileged) processes may send signals to container processes.
  signal (receive) peer=unconfined,
  # runc may send signals to container processes.
  signal (receive) peer=runc,
  # crun may send signals to container processes.
  signal (receive) peer=crun,
  # Manager may send signals to container processes.
  signal (receive) peer=unconfined,
  # Container processes may send signals amongst themselves.
  signal (send,receive) peer=cri-containerd.apparmor.d,
  # With kernel.apparmor_restrict_unprivileged_unconfined=1, an unprivileged
  # profile change is converted to stacking, producing "cri-containerd.apparmor.d//&unconfined".
  # Allow signals to peers with this stacked label as well.
  signal (send,receive) peer=cri-containerd.apparmor.d//&unconfined,


  deny @{PROC}/* w,   # deny write for all files directly in /proc (not in a subdir)
  # deny write to files not in /proc/<number>/** or /proc/sys/**
  deny @{PROC}/{[^1-9/],[^1-9/][^0-9/],[^1-9s/][^0-9y/][^0-9s/],[^1-9/][^0-9/][^0-9/][^0-9/]*}/** w,
  deny @{PROC}/sys/[^k]** w,  # deny /proc/sys except /proc/sys/k* (effectively /proc/sys/kernel)
  deny @{PROC}/sys/kernel/{?,??,[^s][^h][^m]**} w,  # deny everything except shm* in /proc/sys/kernel/
  deny @{PROC}/sysrq-trigger rwklx,
  deny @{PROC}/kcore rwklx,

  deny mount,

  deny /sys/[^f]*/** wklx,
  deny /sys/f[^s]*/** wklx,
  deny /sys/fs/[^c]*/** wklx,
  deny /sys/fs/c[^g]*/** wklx,
  deny /sys/fs/cg[^r]*/** wklx,
  deny /sys/firmware/** rwklx,
  deny /sys/devices/virtual/powercap/** rwklx,
  deny /sys/kernel/security/** rwklx,

  # allow processes within the container to trace each other,
  # provided all other LSM and yama setting allow it.
  ptrace (trace,tracedby,read,readby) peer=cri-containerd.apparmor.d,
  # Same stacked-label peer as the signal rule above.
  ptrace (trace,tracedby,read,readby) peer=cri-containerd.apparmor.d//&unconfined,
}
