use qualification.ci.kernel

test kernel_space_is_checked_per_volume [error] {
  let large = 17GiB
  let small = large - 1
  assert kernel.select_workspace(p"workspace", large, large)? == p"workspace"
  assert kernel.select_workspace(p"workspace", small, large)? == p"/mnt"
  assert kernel.select_workspace(p"workspace", small, small) is Err(_)
  assert kernel.select_workspace(p"workspace", small, 0) is Err(_)
}
