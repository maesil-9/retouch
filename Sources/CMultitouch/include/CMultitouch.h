#ifndef CMULTITOUCH_H
#define CMULTITOUCH_H

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <stdbool.h>
#include <stdint.h>

// MultitouchSupport.framework의 MTTouch 구조체 (64비트에서 96바이트).
// jitouch와 OpenMultitouchSupport가 쓰는 배치와 같다.
typedef struct { float x, y; } cmt_point;
typedef struct { cmt_point pos, vel; } cmt_readout;

typedef struct {
    int32_t frame;
    double timestamp;
    int32_t identifier;
    int32_t state;        // 0 없음 1 범위 진입 2 호버 3 접촉 시작 4 접촉 중 5 접촉 끝 6 머무름 7 범위 밖
    int32_t finger_id;
    int32_t hand_id;
    cmt_readout normalized;   // 0..1, 원점은 왼쪽 아래
    float size;
    int32_t zero1;
    float angle;
    float major_axis;
    float minor_axis;
    cmt_readout mm;           // 밀리미터로 추정, M0에서 확인
    int32_t zero2[2];
    float unk2;
} cmt_touch;

typedef const void *cmt_device;
typedef void (*cmt_frame_handler)(cmt_device device, const cmt_touch *touches, int32_t count, double timestamp, int32_t frame);

/// 0이면 성공. 실패하면 cmt_load_error()에 이유가 남는다.
int32_t cmt_load(void);
const char *cmt_load_error(void);
/// 선택 기호 중 없는 것 (쉼표로 구분)
const char *cmt_missing_optional(void);
size_t cmt_touch_size(void);

CFArrayRef cmt_copy_device_list(void) CF_RETURNS_RETAINED;
void cmt_set_handler(cmt_frame_handler handler);

int32_t cmt_start(cmt_device device);
int32_t cmt_stop(cmt_device device);
bool cmt_is_running(cmt_device device);

int32_t cmt_family_id(cmt_device device);
uint64_t cmt_device_id(cmt_device device);
bool cmt_is_builtin(cmt_device device);
void cmt_surface(cmt_device device, int32_t *width, int32_t *height);
void cmt_sensor_dims(cmt_device device, int32_t *rows, int32_t *cols);
io_service_t cmt_service(cmt_device device);

#endif
