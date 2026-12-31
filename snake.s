# =====================================================================
# Autoplaying Snake (RV32I only)
# Setup: I/O tab -> add "LED Matrix", set Width = 16, Height = 16
# Processor: 5-stage (with/without forwarding & hazard detection)
#
# Register map (kept for the whole program across all subroutines)
# s0  = LED matrix base address (Memory-Mapped I/O pointer)
# s2  = ring-buffer index of snake HEAD (0..255 write pointer)
# s3  = ring-buffer index of snake TAIL (0..255 read/erase pointer)
# s4  = food cell index (0..255)
# s5  = 16-bit LFSR state (pseudo-random number generator)
# s6  = score (foods eaten in the current round)
# s7  = total moves made across rounds (used for CPI benchmarking)
# s8  = candidate / new head cell for the current move
# s9  = colour of snake (green: 0x00FF00)
# s10 = colour of food (red: 0xFF0000)
# s11 = delay per move (set to 0 for CPI measurements)
#
# A "cell index" is y*16 + x (row-major 0..255), which is also the LED
# matrix pixel index, so pixel address = LED_MATRIX_0_BASE + 4*cell.
# =====================================================================

.data                                # Start of RAM data segment
dx:    .word 0, 0, -1, 1             # X-deltas for Up(0), Down(0), Left(-1), Right(+1)
dy:    .word -1, 1, 0, 0             # Y-deltas for Up(-1), Down(+1), Left(0), Right(0) [top-left is (0,0)]
board: .zero 256                     # 256-byte collision grid (1 = snake body, 0 = empty)
snake: .zero 256                     # 256-byte circular queue storing snake segment cell indices

.text                                # Start of executable instruction segment
.globl main                          # Export 'main' as the program entry point for Ripes
main:
    li s0, LED_MATRIX_0_BASE         # Load MMIO base address of the 16x16 LED Matrix
    li s5, 0xACE1                    # Initialize non-zero 16-bit LFSR seed (0 locks LFSR forever)
    li s7, 0                         # Reset cumulative move counter to 0
    li s9, 0x00FF00                  # Store 24-bit RGB Green color for the snake
    li s10, 0xFF0000                 # Store 24-bit RGB Red color for the food
    li s11, 5000                     # Set visual animation delay loop count (0 = benchmark mode)

new_game:
    jal ra, clear_all                # Wipe board array and turn off all 256 LEDs
    li s2, 0                         # Reset ring-buffer HEAD pointer to index 0
    li s3, 0                         # Reset ring-buffer TAIL pointer to index 0
    li s6, 0                         # Reset round score to 0
    li t0, 136                       # Starting cell index: (x=8, y=8) -> 8*16 + 8 = 136 (center)
    la t1, snake                     # Load base address of snake ring buffer
    sb t0, 0(t1)                     # Store starting cell 136 at snake[0]
    la t1, board                     # Load base address of board occupancy grid
    add t1, t1, t0                   # Compute address &board[136]
    li t2, 1                         # Value 1 = occupied
    sb t2, 0(t1)                     # Mark board[136] = 1
    mv a0, t0                        # Arg a0 = cell index 136
    mv a1, s9                        # Arg a1 = green color
    jal ra, draw_cell                # Draw initial green snake head at center
    jal ra, place_food               # Spawn first red food pixel at a random empty cell

game_loop:
    mv a0, s11                       # Pass delay count (s11) into argument a0
    jal ra, delay                    # Pause so movement is visible to human eyes

    jal ra, choose_move              # Call greedy AI -> returns best next cell in a0, or -1 if trapped
    bltz a0, game_over               # If a0 < 0 (-1), no safe moves exist -> jump to game_over
    mv s8, a0                        # Save chosen next cell into s8 across upcoming calls
    addi s7, s7, 1                   # Increment total moves counter

    # ---- optional stop after N moves (for deterministic CPI benchmarking) ----
    # li t0, 621                     # Target move count for fixed workload comparison
    # beq s7, t0, finish             # Exit cleanly once 621 moves are completed

    # ---- advance head ----
    addi s2, s2, 1                   # Advance ring-buffer HEAD pointer by 1
    andi s2, s2, 255                 # Wrap HEAD pointer modulo 256 (fast bitwise & 0xFF)
    la t0, snake                     # Load base address of snake array
    add t0, t0, s2                   # Compute address &snake[HEAD]
    sb s8, 0(t0)                     # Store new head cell index into snake[HEAD]
    la t0, board                     # Load base address of board array
    add t0, t0, s8                   # Compute address &board[new_head]
    li t1, 1                         # Value 1 = occupied
    sb t1, 0(t0)                     # Mark board[new_head] = 1
    mv a0, s8                        # Arg a0 = new_head cell index
    mv a1, s9                        # Arg a1 = green color
    jal ra, draw_cell                # Light up new head pixel in green

    beq s8, s4, ate                  # If new_head == food_cell, skip tail removal (snake grows!)

    # ---- remove tail (only runs when food was NOT eaten) ----
    la t0, snake                     # Load base address of snake array
    add t0, t0, s3                   # Compute address &snake[TAIL]
    lbu a0, 0(t0)                    # Load oldest tail cell index (unsigned byte 0..255)
    la t0, board                     # Load base address of board array
    add t0, t0, a0                   # Compute address &board[old_tail]
    sb zero, 0(t0)                   # Mark board[old_tail] = 0 (cell is now free)
    li a1, 0                         # Arg a1 = black color (0x000000)
    jal ra, draw_cell                # Turn off LED pixel at old tail cell
    addi s3, s3, 1                   # Advance ring-buffer TAIL pointer by 1
    andi s3, s3, 255                 # Wrap TAIL pointer modulo 256
    j game_loop                      # Repeat for next game tick

ate:
    addi s6, s6, 1                   # Increment current game score by 1
    jal ra, place_food               # Spawn new red food at a random empty cell
    j game_loop                      # Repeat for next game tick

# ---------------------------------------------------------------------
# game_over: show score as blue pixels on the top row, pause, restart
# ---------------------------------------------------------------------
game_over:
    jal ra, clear_all                # Wipe board and LED matrix clean
    li t0, 0                         # Column counter x = 0 (top row y = 0)
    li t1, 0x0000FF                  # Load 24-bit RGB Blue color
    li t2, 16                        # Top row limit (max 16 pixels wide)
go_loop:
    bge t0, s6, go_done              # Stop if drawn pixels == current score (s6)
    bge t0, t2, go_done              # Stop if drawn pixels == 16 (don't spill to row 2)
    slli t3, t0, 2                   # Byte offset = x * 4 bytes per pixel
    add t3, t3, s0                   # Pixel address = LED_MATRIX_0_BASE + 4*x
    sw t1, 0(t3)                     # Light up pixel (x, 0) in blue
    addi t0, t0, 1                   # Next column x++
    j go_loop                        # Loop until score bar is drawn
go_done:
    li a0, 3000                      # Arg a0 = 3000 delay iterations
    jal ra, delay                    # Pause so user can view the blue score bar
    j new_game                       # Automatically start a fresh round

finish:                              # Ripes exit syscall (used for CPI benchmarking)
    li a7, 10                        # Load ecall service code 10 (Exit program)
    ecall                            # Halt simulation cleanly

# ---------------------------------------------------------------------
# choose_move: greedy autopilot (1-step Manhattan distance lookahead)
# Returns a0 = chosen cell index (0..255), or -1 if trapped.
# ---------------------------------------------------------------------
choose_move:
    la t0, snake                     # Load base address of snake array
    add t0, t0, s2                   # Compute address &snake[HEAD]
    lbu t0, 0(t0)                    # Load current head cell index (0..255)
    andi t1, t0, 15                  # hx = head_cell % 16 (lower 4 bits = X)
    srli t2, t0, 4                   # hy = head_cell / 16 (upper 4 bits = Y)
    andi t3, s4, 15                  # fx = food_cell % 16
    srli t4, s4, 4                   # fy = food_cell / 16
    la t5, dx                        # Load base address of dx lookup table
    la t6, dy                        # Load base address of dy lookup table
    la a2, board                     # Load base address of board collision grid
    li a0, -1                        # Default return = -1 (assumes trapped until safe move found)
    li a1, 1000                      # Initialize best_distance = 1000 (higher than max grid dist 30)
    li a3, 0                         # Direction byte offset (0, 4, 8, 12)
    li a5, 16                        # Constant 16 (loop limit AND grid width/height)
dir_loop:
    bge a3, a5, dir_done             # If offset >= 16, all 4 directions checked -> exit
    add a6, t5, a3                   # Address &dx[dir]
    lw a6, 0(a6)                     # Load dx[dir]
    add a6, a6, t1                   # nx = hx + dx[dir] (candidate X)
    bgeu a6, a5, dir_next            # Unsigned check: rejects both nx < 0 (0xFFFFFFFF) AND nx >= 16
    add a7, t6, a3                   # Address &dy[dir]
    lw a7, 0(a7)                     # Load dy[dir]
    add a7, a7, t2                   # ny = hy + dy[dir] (candidate Y)
    bgeu a7, a5, dir_next            # Unsigned check: rejects both ny < 0 AND ny >= 16
    slli a4, a7, 4                   # ny * 16
    or a4, a4, a6                    # candidate_cell = (ny * 16) | nx
    add t0, a2, a4                   # Address &board[candidate_cell]
    lbu t0, 0(t0)                    # Load occupancy flag (0 or 1)
    bnez t0, dir_next                # If != 0, snake body blocks this cell -> skip
    sub a6, a6, t3                   # Compute nx - fx
    bgez a6, abs_x_ok                # If >= 0, already positive
    sub a6, zero, a6                 # Else negate: a6 = |nx - fx|
abs_x_ok:
    sub a7, a7, t4                   # Compute ny - fy
    bgez a7, abs_y_ok                # If >= 0, already positive
    sub a7, zero, a7                 # Else negate: a7 = |ny - fy|
abs_y_ok:
    add t0, a6, a7                   # Manhattan distance = |nx - fx| + |ny - fy|
    bge t0, a1, dir_next             # If distance >= best_distance, ignore
    mv a1, t0                        # Update best_distance
    mv a0, a4                        # Update best_cell
dir_next:
    addi a3, a3, 4                   # Advance byte offset to next word (+4 bytes)
    j dir_loop                       # Check next direction
dir_done:
    ret                              # Return winning cell in a0 (leaf function, ra untouched)

# ---------------------------------------------------------------------
# place_food: pick random empty cell -> s4, draw it red
# ---------------------------------------------------------------------
place_food:
    addi sp, sp, -4                  # Allocate 4 bytes on stack (non-leaf function!)
    sw ra, 0(sp)                     # Save return address ra before calling rand8/draw_cell
pf_retry:
    jal ra, rand8                    # Generate pseudo-random cell index (0..255) in a0
    la t0, board                     # Load base address of board array
    add t0, t0, a0                   # Compute address &board[random_cell]
    lbu t0, 0(t0)                    # Load occupancy byte
    bnez t0, pf_retry                # If occupied by snake (!= 0), reject and roll again
    mv s4, a0                        # Save valid empty cell index into s4
    mv a1, s10                       # Arg a1 = red color (0xFF0000)
    jal ra, draw_cell                # Draw food pixel on LED matrix
    lw ra, 0(sp)                     # Restore original return address from stack
    addi sp, sp, 4                   # Deallocate 4 bytes from stack
    ret                              # Return to new_game or ate

# ---------------------------------------------------------------------
# rand8: 16-bit Galois LFSR (taps 0xB400), 8 steps, returns low byte
# ---------------------------------------------------------------------
rand8:
    li t2, 8                         # Run 8 shift steps to generate 8 fresh random bits
r_loop:
    andi t0, s5, 1                   # Extract LSB (bit 0) of LFSR state
    srli s5, s5, 1                   # Shift 16-bit LFSR state right by 1 bit
    beqz t0, r_skip                  # If shifted-out bit was 0, skip feedback XOR
    li t1, 0xB400                    # Maximal-period 16-bit Galois tap mask (65,535 states)
    xor s5, s5, t1                   # Apply feedback polynomial taps via XOR
r_skip:
    addi t2, t2, -1                  # Decrement step counter
    bnez t2, r_loop                  # Repeat until all 8 bits are shifted
    andi a0, s5, 255                 # Mask lower 8 bits -> returns 0..255 in a0
    ret                              # Return to place_food

# ---------------------------------------------------------------------
# draw_cell(a0 = cell index, a1 = colour)
# ---------------------------------------------------------------------
draw_cell:
    slli t0, a0, 2                   # Byte offset = cell_index * 4 (4 bytes per pixel)
    add t0, t0, s0                   # Pixel MMIO address = LED_MATRIX_0_BASE + offset
    sw a1, 0(t0)                     # Write 32-bit RGB color word directly to LED hardware
    ret                              # Return to caller

# ---------------------------------------------------------------------
# clear_all: zero the board array and every LED pixel in one pass
# ---------------------------------------------------------------------
clear_all:
    la t0, board                     # Load base address of RAM board array
    li t1, 0                         # Loop index i = 0
    li t2, 256                       # Loop bound = 256 cells
ca_loop:
    add t3, t0, t1                   # Compute address &board[i]
    sb zero, 0(t3)                   # Set board[i] = 0 (1 byte)
    slli t3, t1, 2                   # Compute pixel offset i * 4
    add t3, t3, s0                   # Compute MMIO address &LED_MATRIX[i]
    sw zero, 0(t3)                   # Set LED pixel to 0x000000 (black, 4 bytes)
    addi t1, t1, 1                   # i++
    blt t1, t2, ca_loop              # Repeat for all 256 cells
    ret                              # Return to new_game or game_over

# ---------------------------------------------------------------------
# delay(a0 = count): busy-wait so the animation is visible
# ---------------------------------------------------------------------
delay:
    beqz a0, d_done                  # If delay count == 0 (benchmark mode), exit immediately
d_loop:
    addi a0, a0, -1                  # Decrement counter
    bnez a0, d_loop                  # Spin until counter reaches 0 (causes control hazards)
d_done:
    ret                              # Return to caller
