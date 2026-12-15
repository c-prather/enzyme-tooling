#pragma once

extern "C" double square(double x);

#ifdef EXAMPLE_WITH_ENZYME
extern "C" double dsquare(double x);
#endif