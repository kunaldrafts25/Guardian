package com.company.guardian

internal class ScreenSosGesture(initiallyInteractive: Boolean) {
    private companion object {
        const val MIN_TRANSITION_GAP_MS = 150L
        const val GESTURE_WINDOW_MS = 3000L
        const val COOLDOWN_MS = 3000L
    }

    private var interactive = initiallyInteractive
    private var lastTransitionAt: Long? = null
    private var lastTriggerAt: Long? = null
    private val transitions = ArrayDeque<Long>(3)

    fun onScreenStateChanged(isInteractive: Boolean, now: Long): Boolean {
        if (isInteractive == interactive) return false
        interactive = isInteractive

        val previous = lastTransitionAt
        lastTransitionAt = now
        if (previous != null && now - previous < MIN_TRANSITION_GAP_MS) {
            transitions.clear()
            return false
        }
        if (lastTriggerAt?.let { now - it < COOLDOWN_MS } == true) return false

        while (transitions.isNotEmpty() && now - transitions.first() > GESTURE_WINDOW_MS) {
            transitions.removeFirst()
        }
        transitions.addLast(now)
        if (transitions.size < 3) return false

        transitions.clear()
        lastTriggerAt = now
        return true
    }
}
