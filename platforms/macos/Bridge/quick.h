typedef struct QAEngine QAEngine;
QAEngine *qa_create_v1(void);
char *qa_request_v1(QAEngine *, const char *json);
void qa_free_v1(char *);
void qa_destroy_v1(QAEngine *);
