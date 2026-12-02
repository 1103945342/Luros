// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Luros bundled OLLVM passes for LLVM 16 (New Pass Manager, opaque pointers).
//
// Passes registered on `ollvm-opt`:
//   - luros-split : Basic block splitting
//   - luros-fla   : Control flow flattening (switch dispatcher + SSA demotion)
//   - luros-bcf   : Bogus control flow (volatile opaque predicates)
//   - luros-sub   : Instruction substitution (MBA / bitwise identities)
//   - luros-ibr   : Indirect branches via per-function jump tables

#include "LurosOLLVM.h"

#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/IR/BasicBlock.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/Function.h"
#include "llvm/IR/GlobalVariable.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Intrinsics.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/PassManager.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/Transforms/Utils/Local.h"

#include <algorithm>
#include <cstdint>
#include <cstdlib>
#include <random>
#include <vector>

using namespace llvm;

namespace {

std::mt19937_64 makeRNG() {
  if (const char *env = std::getenv("LUROS_OLLVM_SEED")) {
    char *end = nullptr;
    unsigned long long seed = std::strtoull(env, &end, 0);
    if (end && *end == '\0') {
      return std::mt19937_64(static_cast<uint64_t>(seed));
    }
  }
  std::random_device rd;
  uint64_t hi = static_cast<uint64_t>(rd());
  uint64_t lo = static_cast<uint64_t>(rd());
  return std::mt19937_64((hi << 32) ^ lo);
}

/// Returns false for functions whose CFG or ABI constraints must not be
/// rewritten (exception handling, coroutines, musttail, naked, inline stubs).
bool isObfuscatableFunction(const Function &F) {
  if (F.isDeclaration())
    return false;
  if (F.hasAvailableExternallyLinkage())
    return false;
  if (F.hasFnAttribute(Attribute::Naked))
    return false;
  if (F.hasPersonalityFn())
    return false;
  if (F.getName().startswith("__luros_") || F.getName().startswith("llvm."))
    return false;

  for (const BasicBlock &BB : F) {
    for (const Instruction &I : BB) {
      if (isa<InvokeInst>(I) || isa<LandingPadInst>(I) ||
          isa<CatchSwitchInst>(I) || isa<CatchPadInst>(I) ||
          isa<CleanupPadInst>(I) || isa<IndirectBrInst>(I) ||
          isa<CallBrInst>(I)) {
        return false;
      }
      if (const auto *CB = dyn_cast<CallBase>(&I)) {
        if (CB->isMustTailCall())
          return false;
        if (const Function *Callee = CB->getCalledFunction()) {
          StringRef Name = Callee->getName();
          if (Name.startswith("llvm.coro.") || Name.startswith("llvm.eh."))
            return false;
        }
      }
    }
  }
  return true;
}

GlobalVariable *getOrCreateOpaqueGlobal(Module &M, StringRef Name,
                                        uint32_t InitVal) {
  if (GlobalVariable *GV = M.getNamedGlobal(Name))
    return GV;
  Type *I32 = Type::getInt32Ty(M.getContext());
  auto *GV = new GlobalVariable(M, I32, /*isConstant=*/false,
                                GlobalValue::PrivateLinkage,
                                ConstantInt::get(I32, InitVal), Name);
  GV->setAlignment(Align(4));
  return GV;
}

// ---------------------------------------------------------------------------
// 1. Basic Block Splitting (`luros-split`)
// ---------------------------------------------------------------------------

struct LurosSplitPass : public PassInfoMixin<LurosSplitPass> {
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &) {
    if (!isObfuscatableFunction(F))
      return PreservedAnalyses::all();

    auto RNG = makeRNG();
    SmallVector<BasicBlock *, 32> OrigBBs;
    for (BasicBlock &BB : F)
      OrigBBs.push_back(&BB);

    bool Changed = false;
    BasicBlock *EntryBB = &F.getEntryBlock();

    for (BasicBlock *BB : OrigBBs) {
      SmallVector<Instruction *, 32> Candidates;
      for (Instruction &I : *BB) {
        if (isa<PHINode>(I) || isa<AllocaInst>(I) || I.isTerminator())
          continue;
        if (isa<DbgInfoIntrinsic>(I))
          continue;
        // Keep entry-block allocas together before any split.
        if (BB == EntryBB && isa<AllocaInst>(I))
          continue;
        Candidates.push_back(&I);
      }
      // In entry block, only split after the last alloca.
      if (BB == EntryBB) {
        Instruction *LastAlloca = nullptr;
        for (Instruction &I : *BB) {
          if (isa<AllocaInst>(I))
            LastAlloca = &I;
        }
        if (LastAlloca) {
          bool SeenLast = false;
          SmallVector<Instruction *, 32> Filtered;
          for (Instruction &I : *BB) {
            if (&I == LastAlloca) {
              SeenLast = true;
              continue;
            }
            if (SeenLast && !isa<PHINode>(I) && !I.isTerminator() &&
                !isa<DbgInfoIntrinsic>(I)) {
              Filtered.push_back(&I);
            }
          }
          Candidates = std::move(Filtered);
        }
      }

      if (Candidates.size() < 4)
        continue;

      size_t Mid = Candidates.size() / 2;
      if (Mid == 0 || Mid >= Candidates.size())
        continue;
      if ((RNG() % 100) >= 65)
        continue;

      BB->splitBasicBlock(Candidates[Mid], BB->getName() + ".luros.split");
      Changed = true;
    }

    return Changed ? PreservedAnalyses::none() : PreservedAnalyses::all();
  }
};

// ---------------------------------------------------------------------------
// 2. Control Flow Flattening (`luros-fla`)
// ---------------------------------------------------------------------------

void fixStack(Function &F) {
  SmallVector<PHINode *, 32> TmpPhi;
  SmallVector<Instruction *, 64> TmpReg;
  BasicBlock *EntryBB = &F.getEntryBlock();

  do {
    TmpPhi.clear();
    TmpReg.clear();

    for (BasicBlock &BB : F) {
      for (Instruction &I : BB) {
        if (auto *PN = dyn_cast<PHINode>(&I)) {
          TmpPhi.push_back(PN);
          continue;
        }
        if (isa<AllocaInst>(I) && I.getParent() == EntryBB)
          continue;
        if (I.getType()->isVoidTy() || I.getType()->isTokenTy())
          continue;

        bool Escapes = false;
        for (User *U : I.users()) {
          if (auto *UI = dyn_cast<Instruction>(U)) {
            if (UI->getParent() != &BB || isa<PHINode>(UI)) {
              Escapes = true;
              break;
            }
          }
        }
        if (Escapes)
          TmpReg.push_back(&I);
      }
    }

    for (Instruction *I : TmpReg)
      DemoteRegToStack(*I, false);
    for (PHINode *PN : TmpPhi)
      DemotePHIToStack(PN);
  } while (!TmpReg.empty() || !TmpPhi.empty());
}

struct LurosFlattenPass : public PassInfoMixin<LurosFlattenPass> {
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &) {
    if (!isObfuscatableFunction(F))
      return PreservedAnalyses::all();

    // Skip functions containing SwitchInst or token-typed instructions for
    // safety across Swift/ObjC IR.
    for (BasicBlock &BB : F) {
      if (isa<SwitchInst>(BB.getTerminator()))
        return PreservedAnalyses::all();
      for (Instruction &I : BB) {
        if (I.getType()->isTokenTy())
          return PreservedAnalyses::all();
      }
    }

    SmallVector<BasicBlock *, 32> OrigBBs;
    for (BasicBlock &BB : F)
      OrigBBs.push_back(&BB);

    if (OrigBBs.size() <= 1)
      return PreservedAnalyses::all();

    BasicBlock *EntryBB = OrigBBs.front();
    OrigBBs.erase(OrigBBs.begin());

    // If the entry block ends with a conditional branch, split it so the
    // branch itself becomes a flattened block in OrigBBs.
    Instruction *EntryTerm = EntryBB->getTerminator();
    if (auto *BI = dyn_cast<BranchInst>(EntryTerm)) {
      if (BI->isConditional()) {
        BasicBlock *SplitBB =
            EntryBB->splitBasicBlock(BI, EntryBB->getName() + ".luros.entry");
        OrigBBs.insert(OrigBBs.begin(), SplitBB);
      }
    } else {
      return PreservedAnalyses::all();
    }

    if (OrigBBs.size() < 2)
      return PreservedAnalyses::all();

    LLVMContext &Ctx = F.getContext();
    IntegerType *I32 = Type::getInt32Ty(Ctx);
    auto RNG = makeRNG();

    // Assign a unique random state ID to each flattened block.
    DenseMap<BasicBlock *, uint32_t> StateID;
    SmallPtrSet<BasicBlock *, 32> InOrig;
    std::vector<uint32_t> UsedIDs;
    UsedIDs.reserve(OrigBBs.size());

    auto nextUniqueID = [&]() -> uint32_t {
      while (true) {
        uint32_t Cand = static_cast<uint32_t>(RNG());
        if (Cand == 0)
          continue;
        if (std::find(UsedIDs.begin(), UsedIDs.end(), Cand) == UsedIDs.end()) {
          UsedIDs.push_back(Cand);
          return Cand;
        }
      }
    };

    for (BasicBlock *BB : OrigBBs) {
      StateID[BB] = nextUniqueID();
      InOrig.insert(BB);
    }

    // Determine initial target from EntryBB.
    auto *EntryBr = cast<BranchInst>(EntryBB->getTerminator());
    BasicBlock *FirstTarget = EntryBr->getSuccessor(0);
    if (!InOrig.count(FirstTarget))
      return PreservedAnalyses::all();

    // Create dispatcher blocks.
    BasicBlock *LoopEntry =
        BasicBlock::Create(Ctx, "luros.fla.entry", &F, OrigBBs.front());
    BasicBlock *LoopEnd = BasicBlock::Create(Ctx, "luros.fla.end", &F);
    BasicBlock *SwDefault = BasicBlock::Create(Ctx, "luros.fla.default", &F);

    // Allocate switch variable at the start of EntryBB.
    IRBuilder<> EntryAllocaBuilder(&*EntryBB->getFirstInsertionPt());
    AllocaInst *SwVar =
        EntryAllocaBuilder.CreateAlloca(I32, nullptr, "luros.fla.var");

    // Rewrite EntryBB terminator to initialize SwVar and jump to LoopEntry.
    EntryBr->eraseFromParent();
    IRBuilder<> EntryEndBuilder(EntryBB);
    EntryEndBuilder.CreateStore(ConstantInt::get(I32, StateID[FirstTarget]),
                                SwVar);
    EntryEndBuilder.CreateBr(LoopEntry);

    // Build dispatcher switch in LoopEntry.
    IRBuilder<> LoopBuilder(LoopEntry);
    LoadInst *LoadSw = LoopBuilder.CreateLoad(I32, SwVar, "luros.fla.cur");
    SwitchInst *SwInst =
        LoopBuilder.CreateSwitch(LoadSw, SwDefault, OrigBBs.size());

    IRBuilder<> DefBuilder(SwDefault);
    DefBuilder.CreateBr(LoopEnd);

    IRBuilder<> EndBuilder(LoopEnd);
    EndBuilder.CreateBr(LoopEntry);

    for (BasicBlock *BB : OrigBBs) {
      BB->moveBefore(LoopEnd);
      SwInst->addCase(ConstantInt::get(I32, StateID[BB]), BB);
    }

    // Rewrite terminators of flattened blocks to update SwVar and jump to
    // LoopEnd.
    for (BasicBlock *BB : OrigBBs) {
      Instruction *Term = BB->getTerminator();
      auto *BI = dyn_cast<BranchInst>(Term);
      if (!BI)
        continue;

      if (BI->isUnconditional()) {
        BasicBlock *Succ = BI->getSuccessor(0);
        auto It = StateID.find(Succ);
        if (It == StateID.end())
          continue;
        IRBuilder<> B(BI);
        B.CreateStore(ConstantInt::get(I32, It->second), SwVar);
        B.CreateBr(LoopEnd);
        BI->eraseFromParent();
      } else {
        BasicBlock *TrueBB = BI->getSuccessor(0);
        BasicBlock *FalseBB = BI->getSuccessor(1);
        auto ItT = StateID.find(TrueBB);
        auto ItF = StateID.find(FalseBB);
        if (ItT == StateID.end() || ItF == StateID.end())
          continue;
        IRBuilder<> B(BI);
        Value *NextState = B.CreateSelect(
            BI->getCondition(), ConstantInt::get(I32, ItT->second),
            ConstantInt::get(I32, ItF->second), "luros.fla.next");
        B.CreateStore(NextState, SwVar);
        B.CreateBr(LoopEnd);
        BI->eraseFromParent();
      }
    }

    fixStack(F);
    return PreservedAnalyses::none();
  }
};

// ---------------------------------------------------------------------------
// 3. Bogus Control Flow (`luros-bcf`)
// ---------------------------------------------------------------------------

struct LurosBogusControlFlowPass
    : public PassInfoMixin<LurosBogusControlFlowPass> {
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &) {
    if (!isObfuscatableFunction(F))
      return PreservedAnalyses::all();

    LLVMContext &Ctx = F.getContext();
    Module &M = *F.getParent();
    Type *I32 = Type::getInt32Ty(Ctx);
    auto RNG = makeRNG();

    SmallVector<BasicBlock *, 32> Candidates;
    for (BasicBlock &BB : F) {
      if (&BB == &F.getEntryBlock())
        continue;
      if (isa<BranchInst>(BB.getTerminator()))
        Candidates.push_back(&BB);
    }
    if (Candidates.empty())
      return PreservedAnalyses::all();

    GlobalVariable *GX = getOrCreateOpaqueGlobal(
        M, "__luros_ollvm_x", static_cast<uint32_t>(RNG()));
    GlobalVariable *GY = getOrCreateOpaqueGlobal(
        M, "__luros_ollvm_y", static_cast<uint32_t>(RNG()));

    bool Changed = false;
    unsigned Budget = std::min<unsigned>(10, std::max<unsigned>(1, Candidates.size() / 2));
    unsigned Applied = 0;

    for (BasicBlock *BB : Candidates) {
      if (Applied >= Budget)
        break;
      if ((RNG() % 100) >= 50)
        continue;

      Instruction *FirstNonPhi = BB->getFirstNonPHI();
      if (!FirstNonPhi || FirstNonPhi == BB->getTerminator())
        continue;

      // Split BB into head (PHIs) -> body (real instructions).
      BasicBlock *BodyBB =
          BB->splitBasicBlock(FirstNonPhi, BB->getName() + ".luros.bcf.real");
      // Remove the unconditional branch at the end of BB and replace it with
      // an opaque always-true predicate: ((x * (x - 1)) & 1) == 0.
      BB->getTerminator()->eraseFromParent();

      BasicBlock *BogusBB =
          BasicBlock::Create(Ctx, BB->getName() + ".luros.bcf.junk", &F, BodyBB);

      IRBuilder<> HeadB(BB);
      Value *VX = HeadB.CreateLoad(I32, GX, /*isVolatile=*/true, "luros.bcf.x");
      Value *VY = HeadB.CreateLoad(I32, GY, /*isVolatile=*/true, "luros.bcf.y");
      Value *XSub1 = HeadB.CreateSub(VX, ConstantInt::get(I32, 1));
      Value *Prod = HeadB.CreateMul(VX, XSub1);
      Value *Parity = HeadB.CreateAnd(Prod, ConstantInt::get(I32, 1));
      Value *AlwaysTrue = HeadB.CreateICmpEQ(Parity, ConstantInt::get(I32, 0));
      Value *YCheck = HeadB.CreateICmpSLT(VY, ConstantInt::get(I32, 10));
      Value *Cond = HeadB.CreateOr(AlwaysTrue, YCheck, "luros.bcf.cond");
      HeadB.CreateCondBr(Cond, BodyBB, BogusBB);

      // Bogus block (never taken at runtime, but volatile ops keep it alive).
      IRBuilder<> JunkB(BogusBB);
      Value *JX = JunkB.CreateLoad(I32, GX, /*isVolatile=*/true);
      Value *JM = JunkB.CreateXor(
          JX, ConstantInt::get(I32, static_cast<uint32_t>(RNG() | 1)));
      JunkB.CreateStore(JM, GY, /*isVolatile=*/true);
      JunkB.CreateBr(BodyBB);

      Changed = true;
      ++Applied;
    }

    return Changed ? PreservedAnalyses::none() : PreservedAnalyses::all();
  }
};

// ---------------------------------------------------------------------------
// 4. Instruction Substitution (`luros-sub`)
// ---------------------------------------------------------------------------

struct LurosSubstitutionPass : public PassInfoMixin<LurosSubstitutionPass> {
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &) {
    if (!isObfuscatableFunction(F))
      return PreservedAnalyses::all();

    auto RNG = makeRNG();
    SmallVector<BinaryOperator *, 64> Targets;

    for (BasicBlock &BB : F) {
      for (Instruction &I : BB) {
        auto *BO = dyn_cast<BinaryOperator>(&I);
        if (!BO)
          continue;
        auto *ITy = dyn_cast<IntegerType>(BO->getType());
        if (!ITy)
          continue;
        unsigned Bits = ITy->getBitWidth();
        if (Bits != 8 && Bits != 16 && Bits != 32 && Bits != 64)
          continue;
        if (isa<ConstantInt>(BO->getOperand(0)) &&
            isa<ConstantInt>(BO->getOperand(1)))
          continue;
        switch (BO->getOpcode()) {
        case Instruction::Add:
        case Instruction::Sub:
        case Instruction::Xor:
        case Instruction::Or:
        case Instruction::And:
          if ((RNG() % 100) < 40)
            Targets.push_back(BO);
          break;
        default:
          break;
        }
      }
    }

    if (Targets.empty())
      return PreservedAnalyses::all();

    for (BinaryOperator *BO : Targets) {
      IRBuilder<> B(BO);
      Value *A = BO->getOperand(0);
      Value *BV = BO->getOperand(1);
      Type *Ty = BO->getType();
      Value *Repl = nullptr;
      uint64_t Choice = RNG() % 2;

      switch (BO->getOpcode()) {
      case Instruction::Add:
        if (Choice == 0) {
          // a + b = (a ^ b) + 2 * (a & b)
          Value *X = B.CreateXor(A, BV);
          Value *An = B.CreateAnd(A, BV);
          Value *Sh = B.CreateShl(An, ConstantInt::get(Ty, 1));
          Repl = B.CreateAdd(X, Sh);
        } else {
          // a + b = (a | b) + (a & b)
          Value *O = B.CreateOr(A, BV);
          Value *An = B.CreateAnd(A, BV);
          Repl = B.CreateAdd(O, An);
        }
        break;
      case Instruction::Sub:
        if (Choice == 0) {
          // a - b = (a ^ -b) + 2 * (a & -b)
          Value *NegB = B.CreateSub(ConstantInt::get(Ty, 0), BV);
          Value *X = B.CreateXor(A, NegB);
          Value *An = B.CreateAnd(A, NegB);
          Value *Sh = B.CreateShl(An, ConstantInt::get(Ty, 1));
          Repl = B.CreateAdd(X, Sh);
        } else {
          // a - b = a + (~b + 1)
          Value *NotB = B.CreateXor(BV, ConstantInt::getAllOnesValue(Ty));
          Value *NegB = B.CreateAdd(NotB, ConstantInt::get(Ty, 1));
          Value *O = B.CreateOr(A, NegB);
          Value *An = B.CreateAnd(A, NegB);
          Repl = B.CreateAdd(O, An);
        }
        break;
      case Instruction::Xor:
        if (Choice == 0) {
          // a ^ b = (a | b) - (a & b)
          Value *O = B.CreateOr(A, BV);
          Value *An = B.CreateAnd(A, BV);
          Repl = B.CreateSub(O, An);
        } else {
          // a ^ b = (~a & b) | (a & ~b)
          Value *NA = B.CreateXor(A, ConstantInt::getAllOnesValue(Ty));
          Value *NB = B.CreateXor(BV, ConstantInt::getAllOnesValue(Ty));
          Repl = B.CreateOr(B.CreateAnd(NA, BV), B.CreateAnd(A, NB));
        }
        break;
      case Instruction::Or:
        // a | b = (a ^ b) + (a & b)
        Repl = B.CreateAdd(B.CreateXor(A, BV), B.CreateAnd(A, BV));
        break;
      case Instruction::And:
        // a & b = (a | b) - (a ^ b)
        Repl = B.CreateSub(B.CreateOr(A, BV), B.CreateXor(A, BV));
        break;
      default:
        break;
      }

      if (Repl) {
        BO->replaceAllUsesWith(Repl);
        BO->eraseFromParent();
      }
    }

    return PreservedAnalyses::none();
  }
};

// ---------------------------------------------------------------------------
// 5. Indirect Branches (`luros-ibr`)
// ---------------------------------------------------------------------------

struct LurosIndirectBranchPass
    : public PassInfoMixin<LurosIndirectBranchPass> {
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &) {
    if (!isObfuscatableFunction(F))
      return PreservedAnalyses::all();

    LLVMContext &Ctx = F.getContext();
    Module &M = *F.getParent();
    Type *I32 = Type::getInt32Ty(Ctx);
    Type *PtrTy = PointerType::getUnqual(Ctx);

    SmallVector<BasicBlock *, 32> TargetBBs;
    DenseMap<BasicBlock *, unsigned> TargetIndex;
    SmallVector<BranchInst *, 32> Branches;

    for (BasicBlock &BB : F) {
      auto *BI = dyn_cast<BranchInst>(BB.getTerminator());
      if (!BI)
        continue;
      bool Eligible = true;
      for (unsigned i = 0; i < BI->getNumSuccessors(); ++i) {
        BasicBlock *Succ = BI->getSuccessor(i);
        if (Succ == &F.getEntryBlock()) {
          Eligible = false;
          break;
        }
      }
      if (!Eligible)
        continue;
      Branches.push_back(BI);
      for (unsigned i = 0; i < BI->getNumSuccessors(); ++i) {
        BasicBlock *Succ = BI->getSuccessor(i);
        if (!TargetIndex.count(Succ)) {
          unsigned Idx = TargetBBs.size();
          TargetIndex[Succ] = Idx;
          TargetBBs.push_back(Succ);
        }
      }
    }

    if (TargetBBs.size() < 2 || Branches.empty())
      return PreservedAnalyses::all();

    SmallVector<Constant *, 32> Addrs;
    Addrs.reserve(TargetBBs.size());
    for (BasicBlock *TBB : TargetBBs) {
      Addrs.push_back(BlockAddress::get(&F, TBB));
    }

    ArrayType *TableTy = ArrayType::get(PtrTy, Addrs.size());
    Constant *Init = ConstantArray::get(TableTy, Addrs);
    auto *TableGV = new GlobalVariable(
        M, TableTy, /*isConstant=*/true, GlobalValue::PrivateLinkage, Init,
        "__luros_ibr_" + F.getName());
    TableGV->setAlignment(Align(8));

    Value *Zero = ConstantInt::get(I32, 0);

    for (BranchInst *BI : Branches) {
      IRBuilder<> B(BI);
      Value *IdxVal = nullptr;
      if (BI->isUnconditional()) {
        IdxVal = ConstantInt::get(I32, TargetIndex[BI->getSuccessor(0)]);
      } else {
        IdxVal = B.CreateSelect(
            BI->getCondition(),
            ConstantInt::get(I32, TargetIndex[BI->getSuccessor(0)]),
            ConstantInt::get(I32, TargetIndex[BI->getSuccessor(1)]),
            "luros.ibr.idx");
      }
      Value *SlotPtr = B.CreateInBoundsGEP(TableTy, TableGV, {Zero, IdxVal});
      Value *DestAddr = B.CreateLoad(PtrTy, SlotPtr, /*isVolatile=*/true,
                                     "luros.ibr.dst");
      IndirectBrInst *IBR = B.CreateIndirectBr(DestAddr, BI->getNumSuccessors());
      for (unsigned i = 0; i < BI->getNumSuccessors(); ++i) {
        IBR->addDestination(BI->getSuccessor(i));
      }
      BI->eraseFromParent();
    }

    return PreservedAnalyses::none();
  }
};

} // namespace

namespace luros {

void registerOLLVMPasses(llvm::PassBuilder &PB) {
  PB.registerPipelineParsingCallback(
      [](StringRef Name, FunctionPassManager &FPM,
         ArrayRef<PassBuilder::PipelineElement>) {
        if (Name == "luros-split") {
          FPM.addPass(LurosSplitPass());
          return true;
        }
        if (Name == "luros-fla") {
          FPM.addPass(LurosFlattenPass());
          return true;
        }
        if (Name == "luros-bcf") {
          FPM.addPass(LurosBogusControlFlowPass());
          return true;
        }
        if (Name == "luros-sub") {
          FPM.addPass(LurosSubstitutionPass());
          return true;
        }
        if (Name == "luros-ibr") {
          FPM.addPass(LurosIndirectBranchPass());
          return true;
        }
        return false;
      });
}

} // namespace luros
