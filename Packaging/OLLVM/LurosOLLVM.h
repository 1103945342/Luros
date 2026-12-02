// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Luros bundled OLLVM passes for LLVM 16 (New Pass Manager).

#ifndef LUROS_OLLVM_H
#define LUROS_OLLVM_H

namespace llvm {
class PassBuilder;
}

namespace luros {
/// Registers Luros's OLLVM function passes (`luros-split`, `luros-fla`,
/// `luros-bcf`, `luros-sub`, `luros-ibr`) on `PB` so `ollvm-opt -passes=...`
/// can run them directly with no dynamic plugin loading.
void registerOLLVMPasses(llvm::PassBuilder &PB);
} // namespace luros

#endif // LUROS_OLLVM_H
