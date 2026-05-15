#include <vpi_user.h>
#include <fcntl.h>
#include <poll.h>
#include <unistd.h>
#include <string.h>
#include <errno.h>

static int fifo_fd = -1;

static PLI_INT32 try_read_fifo_calltf(PLI_BYTE8 *user_data) {
    vpiHandle h;
    s_vpi_value val;
    (void)user_data;

    h = vpi_handle(vpiSysTfCall, NULL);

    if (fifo_fd < 0) {
        fifo_fd = open("/tmp/virt_term_in", O_RDONLY | O_NONBLOCK);
        if (fifo_fd < 0) {
            vpi_printf("$try_read_fifo: open failed (%s)\n", strerror(errno));
            val.format = vpiIntVal;
            val.value.integer = -2;
            vpi_put_value(h, &val, NULL, vpiNoDelay);
            return 0;
        }
        /* 打开写端防止 poll 认为管道关闭 */
        int wfd = open("/tmp/virt_term_in", O_WRONLY | O_NONBLOCK);
        if (wfd >= 0) close(wfd);
    }

    /* poll: timeout=0, 不阻塞 */
    {   struct pollfd pfd;
        pfd.fd = fifo_fd;
        pfd.events = POLLIN;
        if (poll(&pfd, 1, 0) > 0 && (pfd.revents & POLLIN)) {
            char ch;
            if (read(fifo_fd, &ch, 1) == 1) {
                val.format = vpiIntVal;
                val.value.integer = (unsigned char)ch;
                vpi_put_value(h, &val, NULL, vpiNoDelay);
                return 0;
            }
        }
    }

    /* 没数据 */
    val.format = vpiIntVal;
    val.value.integer = -1;
    vpi_put_value(h, &val, NULL, vpiNoDelay);
    return 0;
}

void register_sys_func(void) {
    s_vpi_systf_data tf;
    tf.type        = vpiSysFunc;
    tf.sysfunctype = vpiIntFunc;
    tf.tfname      = "$try_read_fifo";
    tf.calltf      = try_read_fifo_calltf;
    tf.compiletf   = NULL;
    tf.sizetf      = NULL;
    tf.user_data   = NULL;
    vpi_register_systf(&tf);
    vpi_printf("$try_read_fifo: registered\n");
}

void (*vlog_startup_routines[])(void) = {
    register_sys_func,
    0
};
