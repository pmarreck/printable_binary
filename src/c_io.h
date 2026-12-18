#ifndef PB_C_IO_H
#define PB_C_IO_H
// Dynamic growing buffer for string building
typedef struct {
    char *data;
    size_t size;
    size_t capacity;
    bool uses_stack;   // True if using stack allocation
    char stack_data[STACK_BUFFER_SIZE];  // Embedded stack buffer
} buffer_t;

// Initialize a buffer with stack allocation if small enough
static void buffer_init(buffer_t *buf, size_t initial_capacity) {
    if (initial_capacity == 0) initial_capacity = INITIAL_BUFFER_SIZE;

    buf->size = 0;

    if (initial_capacity <= STACK_BUFFER_SIZE) {
        // Use embedded stack buffer for small data
        buf->data = buf->stack_data;
        buf->capacity = STACK_BUFFER_SIZE;
        buf->uses_stack = true;
    } else {
        // Use heap allocation for larger buffers
        buf->data = malloc(initial_capacity);
        buf->capacity = initial_capacity;
        buf->uses_stack = false;
        if (!buf->data) {
            fprintf(stderr, "Memory allocation failed\n");
            exit(1);
        }
    }
}

// Grow buffer capacity
static void buffer_grow(buffer_t *buf, size_t min_additional) {
    size_t new_capacity = buf->capacity;
    size_t needed = buf->size + min_additional;

    // Keep growing until we have enough space
    while (new_capacity < needed) {
        new_capacity *= BUFFER_GROW_FACTOR;
    }

    char *new_data;
    if (buf->uses_stack) {
        // Transition from stack to heap
        new_data = malloc(new_capacity);
        if (!new_data) {
            fprintf(stderr, "Memory allocation failed\n");
            exit(1);
        }
        // Copy existing data from stack buffer
        memcpy(new_data, buf->stack_data, buf->size);
        buf->uses_stack = false;
    } else {
        // Regular heap reallocation
        new_data = realloc(buf->data, new_capacity);
        if (!new_data) {
            fprintf(stderr, "Memory reallocation failed\n");
            exit(1);
        }
    }

    buf->data = new_data;
    buf->capacity = new_capacity;
}

// Append data to buffer with automatic growth
static void buffer_append(buffer_t *buf, const void *data, size_t len) {
    if (buf->size + len > buf->capacity) {
        buffer_grow(buf, len);
    }

    memcpy(buf->data + buf->size, data, len);
    buf->size += len;
}

// Append a single character to buffer
static void buffer_append_char(buffer_t *buf, char c) {
    buffer_append(buf, &c, 1);
}

// Prepare buffer for return - ensure data is heap-allocated
static void buffer_prepare_return(buffer_t *buf) {
    if (buf->uses_stack && buf->size > 0) {
        // Need to transition from stack to heap before returning
        char *heap_data = malloc(buf->size);
        if (!heap_data) {
            fprintf(stderr, "Memory allocation failed\n");
            exit(1);
        }
        memcpy(heap_data, buf->stack_data, buf->size);
        buf->data = heap_data;
        buf->capacity = buf->size;
        buf->uses_stack = false;
    }
}

// Free buffer memory
static void buffer_free(buffer_t *buf) {
    if (buf->data && !buf->uses_stack) {
        free(buf->data);
    }
    // Don't set data to NULL for stack buffers since it points to stack_data
    if (!buf->uses_stack) {
        buf->data = NULL;
    }
    buf->size = 0;
    buf->capacity = 0;
}

// Read entire file into memory
static buffer_t read_file(const char *filename) {
    buffer_t buf;
    size_t initial_capacity = INITIAL_BUFFER_SIZE;

    // Try to get file size for better initial allocation
    if (filename && strcmp(filename, "-") != 0) {
        struct stat st;
        if (stat(filename, &st) == 0 && st.st_size > 0) {
            initial_capacity = st.st_size;
        }
    }

    buffer_init(&buf, initial_capacity);

    // Fast path for stdin: use unbuffered read() to avoid libc quirks (notably in Cosmopolitan APE)
    if (!filename || strcmp(filename, "-") == 0) {
        char temp[8192];
        while (1) {
            ssize_t bytes_read = read(STDIN_FILENO, temp, sizeof(temp));
            if (bytes_read > 0) {
                if (buf.size + (size_t)bytes_read >= buf.capacity) {
                    buf.capacity = (buf.size + (size_t)bytes_read) * 2;
                    buf.data = realloc(buf.data, buf.capacity);
                    if (!buf.data) {
                        fprintf(stderr, "Memory allocation failed\n");
                        exit(1);
                    }
                }
                memcpy(buf.data + buf.size, temp, (size_t)bytes_read);
                buf.size += (size_t)bytes_read;
                continue;
            }
            if (bytes_read == 0) {
                break; // EOF
            }
            if (errno == EINTR
#ifdef EAGAIN
                || errno == EAGAIN || errno == EWOULDBLOCK
#endif
            ) {
                continue;
            }
            perror("Error reading input");
            exit(1);
        }
        buffer_prepare_return(&buf);
        return buf;
    }

    // File path case: use stdio for portability
    FILE *file = fopen(filename, "rb");
    if (!file) {
        perror("Error opening file");
        exit(1);
    }

    char temp[8192];
    while (1) {
        size_t bytes_read = fread(temp, 1, sizeof(temp), file);
        if (bytes_read > 0) {
            /* buffer_append routes through buffer_grow, which correctly migrates
             * a stack-backed buffer to the heap. The previous hand-rolled realloc
             * called realloc() directly on buf.data, corrupting/crashing when
             * buf.data still pointed at the 4096-byte stack buffer (e.g. a file
             * of exactly STACK_BUFFER_SIZE bytes). */
            buffer_append(&buf, temp, bytes_read);
            continue;
        }

        if (feof(file)) {
            break;
        }

        if (ferror(file)) {
            if (errno == EINTR
#ifdef EAGAIN
                || errno == EAGAIN || errno == EWOULDBLOCK
#endif
            ) {
                clearerr(file);
                continue;
            }
            perror("Error reading file");
            fclose(file);
            exit(1);
        }
    }

    fclose(file);
    buffer_prepare_return(&buf);
    return buf;
}

#endif
