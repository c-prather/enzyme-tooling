#include <cstdio>

#include "square.hpp"

int main() {
  constexpr double x = 3.0;
  const double y = square(x);
  std::printf("square(%g) = %g\n", x, y);
  if (y != 9.0) {
    return 1;
  }

#ifdef EXAMPLE_WITH_ENZYME
  const double dy = dsquare(x);
  std::printf("d/dx square(%g) = %g\n", x, dy);
  if (dy != 6.0) {
    return 1;
  }
#endif

  return 0;
}