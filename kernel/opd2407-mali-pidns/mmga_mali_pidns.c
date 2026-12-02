// SPDX-License-Identifier: GPL-2.0-only
#include <linux/atomic.h>
#include <linux/bitops.h>
#include <linux/dma-direction.h>
#include <linux/kprobes.h>
#include <linux/module.h>
#include <linux/pid.h>
#include <linux/pid_namespace.h>
#include <linux/sched.h>
#include <linux/sizes.h>
#include <linux/uaccess.h>
#include <linux/utsname.h>

#ifndef CONFIG_ARM64
#error "The verified OPD2407 call instruction is AArch64"
#endif

#define DRIVER_NAME "mali_kbase_mt6897_r44"
#define TARGET_RELEASE "6.1.134-android14-11-o-gd252f36df142-dsext"

#define DRIVER_ANCHOR_OFFSET 0xee44
#define DRIVER_CALL_OFFSET 0x39ecc

struct kbase_device;

/*
 * The loader checks the export CRC and holds the original driver's dependency
 * reference while this module is live. The symbol is used only as a verified
 * .text address anchor.
 */
extern void kbase_sync_single_for_cpu(struct kbase_device *kbdev,
				     dma_addr_t handle, size_t size,
				     enum dma_data_direction dir);

static bool activate;
module_param(activate, bool, 0444);
MODULE_PARM_DESC(activate, "Arm the verified context call site (default: disabled)");

static bool active;
module_param(active, bool, 0444);
MODULE_PARM_DESC(active, "This module enabled the context probe");

static atomic_long_t translated = ATOMIC_LONG_INIT(0);

static int read_translated(char *buffer, const struct kernel_param *param)
{
	return scnprintf(buffer, PAGE_SIZE, "%ld\n",
			 atomic_long_read(param->arg));
}

static const struct kernel_param_ops translated_ops = {
	.get = read_translated,
};
module_param_cb(translated, &translated_ops, &translated, 0444);
MODULE_PARM_DESC(translated, "Number of context calls given a local TGID");

static int fix_context_tgid(struct kprobe *probe, struct pt_regs *regs)
{
	pid_t global_tgid = task_tgid_nr(current);
	pid_t local_tgid;

	if (regs->regs[0] != (u64)global_tgid ||
	    task_active_pid_ns(current) == &init_pid_ns)
		return 0;

	local_tgid = task_tgid_vnr(current);
	if (local_tgid > 0 && local_tgid != global_tgid) {
		regs->regs[0] = local_tgid;
		atomic_long_inc(&translated);
	}

	/* Let the ARM64 kprobe simulate BL and run the original callee. */
	return 0;
}
NOKPROBE_SYMBOL(fix_context_tgid);

static struct kprobe context_probe = {
	.symbol_name = DRIVER_NAME ":kbase_context_common_init",
	.offset = 0x74,
	.flags = KPROBE_FLAG_DISABLED,
	.pre_handler = fix_context_tgid,
};

static bool calls_find_get_pid(unsigned long text, unsigned long site, u32 call)
{
	unsigned long find_pid = (unsigned long)find_get_pid;
	unsigned long target;
	u32 adrp, add, br, pages;
	__le32 plt[3];

	/* BL imm26, with a signed, word-scaled displacement. */
	if ((call & 0xfc000000) != 0x94000000)
		return false;
	target = site + (long)sign_extend32(call & 0x03ffffff, 25) * 4;
	if (target == find_pid)
		return true;

	/* The verified module's executable PLT precedes .text. */
	if (target < text - SZ_1M || target > text - sizeof(plt) ||
	    copy_from_kernel_nofault(plt, (void *)target, sizeof(plt)))
		return false;

	/* ARM64 module PLT: ADRP x16; ADD x16, x16, #imm12; BR x16. */
	adrp = le32_to_cpu(plt[0]);
	add = le32_to_cpu(plt[1]);
	br = le32_to_cpu(plt[2]);
	if ((adrp & 0x9f00001f) != 0x90000010 ||
	    (add & 0xffc003ff) != 0x91000210 ||
	    br != 0xd61f0200)
		return false;

	pages = ((adrp >> 5) & 0x7ffff) << 2 | ((adrp >> 29) & 3);
	target = ALIGN_DOWN(target, SZ_4K)
		 + (long)sign_extend32(pages, 20) * SZ_4K
		 + ((add >> 10) & 0xfff);
	return target == find_pid;
}

static bool valid_context_site(void)
{
	unsigned long text = (unsigned long)kbase_sync_single_for_cpu
			     - DRIVER_ANCHOR_OFFSET;
	unsigned long site = (unsigned long)context_probe.addr;
	__le32 window[7];
	unsigned long start = site - 3 * sizeof(window[0]);

	if (site != text + DRIVER_CALL_OFFSET ||
	    copy_from_kernel_nofault(window, (void *)start, sizeof(window)))
		return false;

	/* Exact adjacent instructions, allowing the two relocated BL operands. */
	return le32_to_cpu(window[0]) == 0xb40003e9 &&
	       (le32_to_cpu(window[1]) & 0xfc000000) == 0x94000000 &&
	       le32_to_cpu(window[2]) == 0xb9576b20 &&
	       le32_to_cpu(window[4]) == 0xb40015e0 &&
	       le32_to_cpu(window[5]) == 0x2a1f03e1 &&
	       le32_to_cpu(window[6]) == 0xaa0003f5 &&
	       calls_find_get_pid(text, site, le32_to_cpu(window[3]));
}

static int __init mmga_mali_pidns_init(void)
{
	int ret;

	if (strcmp(init_utsname()->release, TARGET_RELEASE)) {
		pr_err("mmga_mali_pidns: unexpected kernel release\n");
		return -ENODEV;
	}
	ret = register_kprobe(&context_probe);
	if (ret) {
		pr_err("mmga_mali_pidns: disabled probe registration: %d\n", ret);
		return ret;
	}
	if (!valid_context_site()) {
		pr_err("mmga_mali_pidns: unexpected branch or instruction window\n");
		ret = -EINVAL;
		goto unregister_probe;
	}

	if (activate) {
		ret = enable_kprobe(&context_probe);
		if (!ret && kprobe_disabled(&context_probe))
			ret = -EBUSY;
		if (ret) {
			pr_err("mmga_mali_pidns: cannot arm context probe: %d\n", ret);
			goto unregister_probe;
		}
		active = true;
	}
	pr_info("mmga_mali_pidns: %s context caller verified (%s)\n",
		DRIVER_NAME, active ? "armed" : "disabled");
	return 0;

unregister_probe:
	unregister_kprobe(&context_probe);
	return ret;
}

static void __exit mmga_mali_pidns_exit(void)
{
	unregister_kprobe(&context_probe);
}

module_init(mmga_mali_pidns_init);
module_exit(mmga_mali_pidns_exit);

MODULE_DESCRIPTION("Verified OPD2407 Mali context PID namespace compatibility");
MODULE_LICENSE("GPL");
