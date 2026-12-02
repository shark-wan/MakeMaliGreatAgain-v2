# Only count Mesa swapchain buffers. Toolkits can create unrelated SHM buffers
# for surfaces such as the pointer.
/\{mesa vk display queue\}[[:blank:]]+-> wl_shm_pool[#@][0-9]+\.create_buffer\(/ { shm++ }
/\{mesa vk display queue\}[[:blank:]]+-> zwp_linux_buffer_params_v1[#@][0-9]+\.create(_immed)?\(/ { dmabuf++ }
END {
    printf "shm=%d\ndmabuf=%d\n", shm, dmabuf
    if (required == "shm") exit !(shm && !dmabuf)
    if (required == "dmabuf") exit !(dmabuf && !shm)
}
