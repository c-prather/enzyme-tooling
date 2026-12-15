#include "square.hpp"

extern "C" double square(double x) { return x * x; }

#ifdef EXAMPLE_WITH_ENZYME
// Enzyme's C++ frontend does not declare this implicitly.
extern "C" double __enzyme_autodiff(void *, ...);

extern "C" double dsquare(double x) {
  return __enzyme_autodiff(reinterpret_cast<void *>(&square), x);
}
#endif