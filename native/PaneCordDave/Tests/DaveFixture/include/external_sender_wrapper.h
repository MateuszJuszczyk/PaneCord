
#include <stdint.h>
#include <stddef.h>
#define DAVE_DECLARE_OPAQUE_HANDLE(name) typedef struct name##__* name
#define DAVE_EXPORT

#ifdef __cplusplus
extern "C" {
#endif

DAVE_DECLARE_OPAQUE_HANDLE(DAVEExternalSenderHandle);

DAVE_EXPORT DAVEExternalSenderHandle daveExternalSenderCreate(uint64_t groupId);
DAVE_EXPORT void daveExternalSenderDestroy(DAVEExternalSenderHandle externalSender);
DAVE_EXPORT void daveExternalSenderGetMarshalledExternalSender(
  DAVEExternalSenderHandle externalSender,
  uint8_t** marshalledExternalSender,
  size_t* length);
DAVE_EXPORT void daveExternalSenderProposeAdd(DAVEExternalSenderHandle externalSender,
                                              uint32_t epoch,
                                              uint8_t* keyPackage,
                                              size_t keyPackageLength,
                                              uint8_t** proposal,
                                              size_t* proposalLength);
DAVE_EXPORT void daveExternalSenderSplitCommitWelcome(DAVEExternalSenderHandle externalSender,
                                                      uint8_t* commitWelcome,
                                                      size_t commitWelcomeLength,
                                                      uint8_t** commit,
                                                      size_t* commitLength,
                                                      uint8_t** welcome,
                                                      size_t* welcomeLength);

DAVE_EXPORT void daveExternalSenderProposeRemove(DAVEExternalSenderHandle, uint32_t, uint32_t, uint8_t**, size_t*);

#ifdef __cplusplus
}
#endif
