package com.company.guardian

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ScreenSosGestureTest {
    @Test
    fun countsThreeTransitionsStartingFromEitherScreenState() {
        for (initialState in listOf(true, false)) {
            val gesture = ScreenSosGesture(initialState)

            assertFalse(gesture.onScreenStateChanged(initialState, 0))
            assertFalse(gesture.onScreenStateChanged(!initialState, 500))
            assertFalse(gesture.onScreenStateChanged(!initialState, 700))
            assertFalse(gesture.onScreenStateChanged(initialState, 1000))
            assertTrue(gesture.onScreenStateChanged(!initialState, 1500))
        }
    }

    @Test
    fun expiresOldTransitionsAndKeepsRecentOnes() {
        val gesture = ScreenSosGesture(true)

        assertFalse(gesture.onScreenStateChanged(false, 500))
        assertFalse(gesture.onScreenStateChanged(true, 2000))
        assertFalse(gesture.onScreenStateChanged(false, 3501))
        assertTrue(gesture.onScreenStateChanged(true, 5000))
    }

    @Test
    fun rapidBurstClearsThePartialGesture() {
        val gesture = ScreenSosGesture(true)

        assertFalse(gesture.onScreenStateChanged(false, 500))
        assertFalse(gesture.onScreenStateChanged(true, 550))
        assertFalse(gesture.onScreenStateChanged(false, 600))
        assertFalse(gesture.onScreenStateChanged(true, 750))
        assertFalse(gesture.onScreenStateChanged(false, 900))
        assertTrue(gesture.onScreenStateChanged(true, 1050))
    }

    @Test
    fun waitsForCooldownAndRequiresThreeFreshTransitions() {
        val gesture = ScreenSosGesture(true)

        assertFalse(gesture.onScreenStateChanged(false, 500))
        assertFalse(gesture.onScreenStateChanged(true, 1000))
        assertTrue(gesture.onScreenStateChanged(false, 1500))
        assertFalse(gesture.onScreenStateChanged(true, 2000))
        assertFalse(gesture.onScreenStateChanged(false, 4000))
        assertFalse(gesture.onScreenStateChanged(true, 4500))
        assertFalse(gesture.onScreenStateChanged(false, 5000))
        assertTrue(gesture.onScreenStateChanged(true, 5500))
    }
}
